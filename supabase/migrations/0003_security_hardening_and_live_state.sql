-- =============================================================================
-- 绿了么 (LvLeMe) — Security Hardening, Narrow RPCs & Dedicated Live State Table
-- =============================================================================
-- Append-only migration (does NOT modify 0001 or 0002).
-- Closes privilege escalation on `couples`, enforces single-active-pairing
-- invariants, separates high-frequency live state from timeline events, binds
-- ciphertext size limits & TTL visibility, and hardens SECURITY DEFINER RPCs.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Couples table hardening: revoke direct UPDATE, add paused_until & unique guards
-- -----------------------------------------------------------------------------
alter table public.couples
  add column if not exists paused_until timestamptz;

-- Drop overly broad member UPDATE policy & revoke direct UPDATE/DELETE privileges
-- so authenticated clients can never unilaterally mutate user_b, status, or
-- resurrect a dissolved pairing. All state transitions go through narrow RPCs.
drop policy if exists "couples_update_member" on public.couples;
revoke update on public.couples from authenticated;
revoke delete on public.couples from authenticated;

-- Prevent a single user from holding multiple concurrent active/paused pairings
-- (cross-column user_a/user_b races are additionally serialized in accept_couple_invite).
create unique index if not exists uq_couples_active_user_a
  on public.couples (user_a)
  where status in ('active', 'paused');

create unique index if not exists uq_couples_active_user_b
  on public.couples (user_b)
  where status in ('active', 'paused') and user_b is not null;

-- Helper: check whether a user already belongs to an active or paused pairing
create or replace function public.has_active_couple(target_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.couples c
    where c.status in ('active', 'paused')
      and (c.user_a = target_user_id or c.user_b = target_user_id)
  );
$$;

revoke all on function public.has_active_couple(uuid) from public;
grant execute on function public.has_active_couple(uuid) to authenticated;

-- Restrict helper functions from 0002 so PUBLIC cannot execute them directly
revoke all on function public.is_couple_member(uuid) from public;
grant execute on function public.is_couple_member(uuid) to authenticated;

revoke all on function public.is_my_partner(uuid) from public;
grant execute on function public.is_my_partner(uuid) to authenticated;

-- Ensure already-paired users cannot insert stray pending invite rows
drop policy if exists "couples_insert_creator" on public.couples;
create policy "couples_insert_creator"
  on public.couples for insert
  with check (
    user_a = auth.uid()
    and user_b is null
    and status = 'pending'
    and not public.has_active_couple(auth.uid())
  );

-- -----------------------------------------------------------------------------
-- 2. Dedicated E2EE live state table (location_live & profile_sync)
-- -----------------------------------------------------------------------------
-- Keeps high-frequency GPS updates and encrypted profile/avatar sync isolated
-- from `encrypted_events` so timeline chat/auto-report/emergency history is
-- never evicted by location telemetry.
create table if not exists public.encrypted_live_state (
  couple_id uuid not null references public.couples(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  category text not null check (category in ('location_live', 'profile_sync')),
  ciphertext_b64 text not null,
  nonce_b64 text not null,
  mac_b64 text not null,
  schema_ver smallint not null default 2,
  updated_at timestamptz not null default now(),
  primary key (couple_id, user_id, category),
  constraint encrypted_live_state_ciphertext_max_len
    check (octet_length(ciphertext_b64) <= 524288)
);

create index if not exists idx_encrypted_live_state_couple_updated
  on public.encrypted_live_state (couple_id, updated_at desc);

drop trigger if exists trg_encrypted_live_state_updated_at on public.encrypted_live_state;
create trigger trg_encrypted_live_state_updated_at
  before update on public.encrypted_live_state
  for each row execute function public.set_updated_at();

alter table public.encrypted_live_state enable row level security;

drop policy if exists "live_state_select_member" on public.encrypted_live_state;
create policy "live_state_select_member"
  on public.encrypted_live_state for select
  using (public.is_couple_member(couple_id));

drop policy if exists "live_state_insert_self" on public.encrypted_live_state;
create policy "live_state_insert_self"
  on public.encrypted_live_state for insert
  with check (user_id = auth.uid() and public.is_couple_member(couple_id));

drop policy if exists "live_state_update_self" on public.encrypted_live_state;
create policy "live_state_update_self"
  on public.encrypted_live_state for update
  using (user_id = auth.uid() and public.is_couple_member(couple_id))
  with check (user_id = auth.uid() and public.is_couple_member(couple_id));

drop policy if exists "live_state_delete_self" on public.encrypted_live_state;
create policy "live_state_delete_self"
  on public.encrypted_live_state for delete
  using (user_id = auth.uid() and public.is_couple_member(couple_id));

grant select, insert, update, delete on public.encrypted_live_state to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.encrypted_live_state;
    exception when duplicate_object then null;
    end;
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 3. Payload size limits, TTL columns & tightened RLS on events and snapshots
-- -----------------------------------------------------------------------------
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'encrypted_events_ciphertext_max_len'
      and conrelid = 'public.encrypted_events'::regclass
  ) then
    alter table public.encrypted_events
      add constraint encrypted_events_ciphertext_max_len
      check (octet_length(ciphertext_b64) <= 524288);
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'encrypted_daily_snapshots_ciphertext_max_len'
      and conrelid = 'public.encrypted_daily_snapshots'::regclass
  ) then
    alter table public.encrypted_daily_snapshots
      add constraint encrypted_daily_snapshots_ciphertext_max_len
      check (octet_length(ciphertext_b64) <= 524288);
  end if;
end $$;

-- Add 14-day TTL column to encrypted_daily_snapshots
alter table public.encrypted_daily_snapshots
  add column if not exists expires_at timestamptz not null default (now() + interval '14 days');

create index if not exists idx_encrypted_daily_snapshots_expires
  on public.encrypted_daily_snapshots (expires_at);

create or replace function public.refresh_daily_snapshot_ttl()
returns trigger
language plpgsql
as $$
begin
  if new.ciphertext_b64 is distinct from old.ciphertext_b64
     and new.expires_at is not distinct from old.expires_at then
    new.expires_at = now() + interval '14 days';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_daily_snapshots_refresh_ttl on public.encrypted_daily_snapshots;
create trigger trg_daily_snapshots_refresh_ttl
  before update on public.encrypted_daily_snapshots
  for each row execute function public.refresh_daily_snapshot_ttl();

-- Tighten encrypted_events RLS: hide expired rows & restrict DELETE to own rows
drop policy if exists "events_select_member" on public.encrypted_events;
create policy "events_select_member"
  on public.encrypted_events for select
  using (public.is_couple_member(couple_id) and expires_at > now());

drop policy if exists "events_delete_member" on public.encrypted_events;
create policy "events_delete_member"
  on public.encrypted_events for delete
  using (sender_id = auth.uid() and public.is_couple_member(couple_id));

-- Hide expired snapshots prior to scheduled purge
drop policy if exists "snapshots_select_member" on public.encrypted_daily_snapshots;
create policy "snapshots_select_member"
  on public.encrypted_daily_snapshots for select
  using (public.is_couple_member(couple_id) and expires_at > now());

drop policy if exists "snapshots_delete_self" on public.encrypted_daily_snapshots;
create policy "snapshots_delete_self"
  on public.encrypted_daily_snapshots for delete
  using (user_id = auth.uid() and public.is_couple_member(couple_id));

-- -----------------------------------------------------------------------------
-- 4. Narrow-privilege SECURITY DEFINER RPCs
-- -----------------------------------------------------------------------------

-- 4a. Atomic invite code redemption with strict single-active-pairing checks
create or replace function public.accept_couple_invite(p_invite_code text)
returns public.couples
language plpgsql
security definer
set search_path = public
as $$
declare
  v_couple public.couples;
  v_uid uuid := auth.uid();
  v_code text;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  v_code := upper(btrim(coalesce(p_invite_code, '')));
  if v_code = '' then
    raise exception 'Invalid or expired invite code';
  end if;

  select * into v_couple
  from public.couples
  where invite_code = v_code
    and status = 'pending'
    and user_b is null
    and (invite_expires_at is null or invite_expires_at > now())
  for update;

  if not found then
    raise exception 'Invalid or expired invite code';
  end if;

  if v_couple.user_a = v_uid then
    raise exception 'Cannot pair with yourself';
  end if;

  -- Serialize concurrent invite redemptions across both participants in
  -- deterministic UUID order to prevent deadlocks and cross-column races.
  perform 1
  from public.profiles
  where id in (v_couple.user_a, v_uid)
  order by id
  for update;

  if exists (
    select 1
    from public.couples
    where status in ('active', 'paused')
      and (user_a = v_uid or user_b = v_uid)
  ) then
    raise exception 'Caller already has an active or paused pairing';
  end if;

  if exists (
    select 1
    from public.couples
    where status in ('active', 'paused')
      and (user_a = v_couple.user_a or user_b = v_couple.user_a)
  ) then
    raise exception 'Inviter already has an active or paused pairing';
  end if;

  -- Clean up any other stale pending invites created by either participant
  delete from public.couples
  where status = 'pending'
    and user_b is null
    and id <> v_couple.id
    and user_a in (v_uid, v_couple.user_a);

  update public.couples
  set user_b = v_uid,
      status = 'active',
      paused_by = null,
      paused_until = null,
      invite_code = null,
      invite_expires_at = null
  where id = v_couple.id
    and status = 'pending'
    and user_b is null
  returning * into v_couple;

  if not found then
    raise exception 'Invite code was already redeemed';
  end if;

  return v_couple;
end;
$$;

revoke all on function public.accept_couple_invite(text) from public;
grant execute on function public.accept_couple_invite(text) to authenticated;

-- 4b. Clean up caller's stale pending invite rows before creating a new invite code
create or replace function public.revoke_my_pending_invites()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_deleted integer := 0;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  delete from public.couples
  where user_a = v_uid
    and status = 'pending'
    and user_b is null;

  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

revoke all on function public.revoke_my_pending_invites() from public;
grant execute on function public.revoke_my_pending_invites() to authenticated;

-- 4c. Pause an active/paused couple pairing (strictly forbids dissolved/pending)
create or replace function public.pause_couple(
  p_couple_id uuid,
  p_paused_until timestamptz default null
)
returns public.couples
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_couple public.couples;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if p_paused_until is not null and p_paused_until <= now() then
    raise exception 'paused_until must be in the future';
  end if;

  select * into v_couple
  from public.couples
  where id = p_couple_id
    and (user_a = v_uid or user_b = v_uid)
  for update;

  if not found then
    raise exception 'Not authorized to pause this pairing';
  end if;

  if v_couple.status not in ('active', 'paused') then
    raise exception 'Cannot pause a % pairing', v_couple.status;
  end if;

  update public.couples
  set status = 'paused',
      paused_by = v_uid,
      paused_until = p_paused_until
  where id = p_couple_id
  returning * into v_couple;

  return v_couple;
end;
$$;

revoke all on function public.pause_couple(uuid, timestamptz) from public;
grant execute on function public.pause_couple(uuid, timestamptz) to authenticated;

-- 4d. Resume a paused/active couple pairing (strictly forbids dissolved resurrection)
create or replace function public.resume_couple(p_couple_id uuid)
returns public.couples
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_couple public.couples;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select * into v_couple
  from public.couples
  where id = p_couple_id
    and (user_a = v_uid or user_b = v_uid)
  for update;

  if not found then
    raise exception 'Not authorized to resume this pairing';
  end if;

  if v_couple.status not in ('active', 'paused') then
    raise exception 'Cannot resume a % pairing', v_couple.status;
  end if;

  update public.couples
  set status = 'active',
      paused_by = null,
      paused_until = null
  where id = p_couple_id
  returning * into v_couple;

  return v_couple;
end;
$$;

revoke all on function public.resume_couple(uuid) from public;
grant execute on function public.resume_couple(uuid) to authenticated;

-- 4e. Write-once couple safety key fingerprint (TOFU anchor on couple row)
create or replace function public.set_couple_key_fingerprint(
  p_couple_id uuid,
  p_fingerprint text
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_couple public.couples;
  v_fp text;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  v_fp := btrim(coalesce(p_fingerprint, ''));
  if v_fp = '' or char_length(v_fp) > 128 then
    raise exception 'Invalid key fingerprint';
  end if;

  select * into v_couple
  from public.couples
  where id = p_couple_id
    and status in ('active', 'paused')
    and (user_a = v_uid or user_b = v_uid)
  for update;

  if not found then
    raise exception 'Not an active member of this pairing';
  end if;

  if v_couple.key_fingerprint is null or btrim(v_couple.key_fingerprint) = '' then
    update public.couples
    set key_fingerprint = v_fp
    where id = p_couple_id;
    return v_fp;
  end if;

  return v_couple.key_fingerprint;
end;
$$;

revoke all on function public.set_couple_key_fingerprint(uuid, text) from public;
grant execute on function public.set_couple_key_fingerprint(uuid, text) to authenticated;

-- 4f. Enhanced dissolve & wipe: also clears encrypted_live_state
create or replace function public.dissolve_couple_and_wipe(p_couple_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  perform 1
  from public.couples
  where id = p_couple_id
    and (user_a = v_uid or user_b = v_uid)
  for update;

  if not found then
    raise exception 'Not authorized to dissolve this pairing';
  end if;

  delete from public.encrypted_live_state where couple_id = p_couple_id;
  delete from public.encrypted_events where couple_id = p_couple_id;
  delete from public.encrypted_daily_snapshots where couple_id = p_couple_id;

  update public.couples
  set status = 'dissolved',
      paused_by = null,
      paused_until = null,
      invite_code = null,
      invite_expires_at = null
  where id = p_couple_id;
end;
$$;

revoke all on function public.dissolve_couple_and_wipe(uuid) from public;
grant execute on function public.dissolve_couple_and_wipe(uuid) to authenticated;

-- 4g. Service-role-only TTL cleanup for expired events & >14-day daily snapshots
create or replace function public.purge_expired_encrypted_events()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted_events integer := 0;
  v_deleted_snapshots integer := 0;
begin
  delete from public.encrypted_events
  where expires_at < now();
  get diagnostics v_deleted_events = row_count;

  delete from public.encrypted_daily_snapshots
  where expires_at < now()
     or updated_at < now() - interval '14 days';
  get diagnostics v_deleted_snapshots = row_count;

  return v_deleted_events + v_deleted_snapshots;
end;
$$;

revoke all on function public.purge_expired_encrypted_events() from public;
revoke all on function public.purge_expired_encrypted_events() from authenticated;
grant execute on function public.purge_expired_encrypted_events() to service_role;

-- Optional daily pg_cron job registration (safe no-op if pg_cron is absent)
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from pg_namespace where nspname = 'cron') then
    begin
      perform cron.unschedule('lvleme_purge_expired_encrypted_data');
    exception when others then
      null;
    end;
    perform cron.schedule(
      'lvleme_purge_expired_encrypted_data',
      '15 3 * * *',
      'select public.purge_expired_encrypted_events();'
    );
  end if;
exception when others then
  null;
end $$;
