-- =============================================================================
-- 绿了么 (LvLeMe) — Row-Level Security (RLS), Pairing RPC & TTL Cleanup
-- =============================================================================

alter table public.profiles enable row level security;
alter table public.couples enable row level security;
alter table public.encrypted_events enable row level security;
alter table public.encrypted_daily_snapshots enable row level security;

-- Helper: check whether current authenticated user is a member of a couple
create or replace function public.is_couple_member(target_couple_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.couples c
    where c.id = target_couple_id
      and c.status in ('active', 'paused')
      and (c.user_a = auth.uid() or c.user_b = auth.uid())
  );
$$;

-- Helper: check whether two users are currently paired
create or replace function public.is_my_partner(target_user_id uuid)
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
      and (
        (c.user_a = auth.uid() and c.user_b = target_user_id)
        or (c.user_b = auth.uid() and c.user_a = target_user_id)
      )
  );
$$;

-- Profiles RLS: read self or active partner; insert/update self only
drop policy if exists "profiles_select_self_or_partner" on public.profiles;
create policy "profiles_select_self_or_partner"
  on public.profiles for select
  using (id = auth.uid() or public.is_my_partner(id));

drop policy if exists "profiles_insert_self" on public.profiles;
create policy "profiles_insert_self"
  on public.profiles for insert
  with check (id = auth.uid());

drop policy if exists "profiles_update_self" on public.profiles;
create policy "profiles_update_self"
  on public.profiles for update
  using (id = auth.uid())
  with check (id = auth.uid());

-- Couples RLS: only participants can view/create/update their pairing
drop policy if exists "couples_select_own" on public.couples;
create policy "couples_select_own"
  on public.couples for select
  using (user_a = auth.uid() or user_b = auth.uid());

drop policy if exists "couples_insert_creator" on public.couples;
create policy "couples_insert_creator"
  on public.couples for insert
  with check (user_a = auth.uid() and user_b is null and status = 'pending');

drop policy if exists "couples_update_member" on public.couples;
create policy "couples_update_member"
  on public.couples for update
  using (user_a = auth.uid() or user_b = auth.uid())
  with check (user_a = auth.uid() or user_b = auth.uid());

-- Atomic invite code redemption RPC (enforces mutual pairing without exposing all invite codes)
create or replace function public.accept_couple_invite(p_invite_code text)
returns public.couples
language plpgsql
security definer
set search_path = public
as $$
declare
  v_couple public.couples;
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select * into v_couple
  from public.couples
  where invite_code = upper(trim(p_invite_code))
    and status = 'pending'
    and (invite_expires_at is null or invite_expires_at > now())
  for update;

  if not found then
    raise exception 'Invalid or expired invite code';
  end if;

  if v_couple.user_a = v_uid then
    raise exception 'Cannot pair with yourself';
  end if;

  update public.couples
  set user_b = v_uid,
      status = 'active',
      invite_code = null,
      invite_expires_at = null
  where id = v_couple.id
  returning * into v_couple;

  return v_couple;
end;
$$;

-- Dissolve pairing & permanently wipe all encrypted records
create or replace function public.dissolve_couple_and_wipe(p_couple_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (
    select 1 from public.couples
    where id = p_couple_id and (user_a = auth.uid() or user_b = auth.uid())
  ) then
    raise exception 'Not authorized to dissolve this pairing';
  end if;

  delete from public.encrypted_events where couple_id = p_couple_id;
  delete from public.encrypted_daily_snapshots where couple_id = p_couple_id;

  update public.couples
  set status = 'dissolved',
      invite_code = null
  where id = p_couple_id;
end;
$$;

-- Encrypted events RLS
drop policy if exists "events_select_member" on public.encrypted_events;
create policy "events_select_member"
  on public.encrypted_events for select
  using (public.is_couple_member(couple_id));

drop policy if exists "events_insert_member" on public.encrypted_events;
create policy "events_insert_member"
  on public.encrypted_events for insert
  with check (sender_id = auth.uid() and public.is_couple_member(couple_id));

drop policy if exists "events_delete_member" on public.encrypted_events;
create policy "events_delete_member"
  on public.encrypted_events for delete
  using (public.is_couple_member(couple_id));

-- Daily encrypted snapshots RLS
drop policy if exists "snapshots_select_member" on public.encrypted_daily_snapshots;
create policy "snapshots_select_member"
  on public.encrypted_daily_snapshots for select
  using (public.is_couple_member(couple_id));

drop policy if exists "snapshots_upsert_self" on public.encrypted_daily_snapshots;
create policy "snapshots_upsert_self"
  on public.encrypted_daily_snapshots for insert
  with check (user_id = auth.uid() and public.is_couple_member(couple_id));

drop policy if exists "snapshots_update_self" on public.encrypted_daily_snapshots;
create policy "snapshots_update_self"
  on public.encrypted_daily_snapshots for update
  using (user_id = auth.uid() and public.is_couple_member(couple_id))
  with check (user_id = auth.uid() and public.is_couple_member(couple_id));

-- Periodic TTL cleanup helper (can be invoked via pg_cron or Edge Function)
create or replace function public.purge_expired_encrypted_events()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deleted integer;
begin
  delete from public.encrypted_events where expires_at < now();
  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

-- Grant minimal required privileges to authenticated role (RLS enforces row ownership)
grant usage on schema public to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select, insert, update on public.couples to authenticated;
grant select, insert, delete on public.encrypted_events to authenticated;
grant select, insert, update, delete on public.encrypted_daily_snapshots to authenticated;
grant execute on function public.accept_couple_invite(text) to authenticated;
grant execute on function public.dissolve_couple_and_wipe(uuid) to authenticated;
grant execute on function public.is_couple_member(uuid) to authenticated;
grant execute on function public.is_my_partner(uuid) to authenticated;

-- Enable Supabase Realtime on encrypted_events and couples (safe if publication exists)
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.encrypted_events;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.couples;
    exception when duplicate_object then null;
    end;
  end if;
end $$;
