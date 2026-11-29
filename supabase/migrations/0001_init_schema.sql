-- =============================================================================
-- 绿了么 (LvLeMe) — Core Zero-Trust E2EE Schema
-- =============================================================================
-- Privacy guarantee:
--   NO plaintext GPS coordinates, street addresses, Wi-Fi SSIDs, chat messages,
--   phone usage metrics, or future social plugin activity are EVER stored here.
--   All sensitive payloads live inside AES-256-GCM encrypted envelopes keyed by
--   the couple's locally derived X25519 + HKDF-SHA256 shared secret.
-- =============================================================================

create extension if not exists "pgcrypto";

-- 1. User profiles (public identity & X25519 public key only)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nickname text not null default '另一半',
  avatar_emoji text not null default '🥑',
  avatar_url text,
  public_key_x25519 text not null,
  device_platform text check (device_platform in ('android', 'ios', 'web', 'desktop')),
  device_model text,
  push_token text,
  last_heartbeat_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 2. Mutual two-way couple pairing
create table if not exists public.couples (
  id uuid primary key default gen_random_uuid(),
  user_a uuid not null references public.profiles(id) on delete cascade,
  user_b uuid references public.profiles(id) on delete set null,
  invite_code text unique,
  invite_expires_at timestamptz,
  status text not null default 'pending'
    check (status in ('pending', 'active', 'paused', 'dissolved')),
  paused_by uuid references public.profiles(id) on delete set null,
  key_fingerprint text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint couples_distinct_partners check (user_b is null or user_a <> user_b)
);

create index if not exists idx_couples_user_a on public.couples (user_a);
create index if not exists idx_couples_user_b on public.couples (user_b);
create index if not exists idx_couples_invite_code
  on public.couples (invite_code)
  where invite_code is not null and status = 'pending';

-- 3. Unified E2EE event envelope
-- Categories cover core couple-guard flows AND future social plugins ('plugin_ext')
create table if not exists public.encrypted_events (
  id uuid primary key default gen_random_uuid(),
  couple_id uuid not null references public.couples(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  category text not null check (category in (
    'location_live',
    'location_batch',
    'auto_report',
    'chat',
    'emergency',
    'emergency_ack',
    'sensitive',
    'plugin_ext'
  )),
  event_ts timestamptz not null default now(),
  ciphertext_b64 text not null,
  nonce_b64 text not null,
  mac_b64 text not null,
  schema_ver smallint not null default 1,
  expires_at timestamptz not null default (now() + interval '30 days')
);

create index if not exists idx_encrypted_events_couple_ts
  on public.encrypted_events (couple_id, event_ts desc);

create index if not exists idx_encrypted_events_couple_cat_ts
  on public.encrypted_events (couple_id, category, event_ts desc);

create index if not exists idx_encrypted_events_expires
  on public.encrypted_events (expires_at);

-- 4. Daily aggregated encrypted snapshot (1 compact row per partner per day)
-- Stores full-day polyline, stay/move segments, and phone usage report
create table if not exists public.encrypted_daily_snapshots (
  couple_id uuid not null references public.couples(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  day_key date not null,
  ciphertext_b64 text not null,
  nonce_b64 text not null,
  mac_b64 text not null,
  schema_ver smallint not null default 1,
  updated_at timestamptz not null default now(),
  primary key (couple_id, user_id, day_key)
);

-- Automatic updated_at trigger
create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists trg_profiles_updated_at on public.profiles;
create trigger trg_profiles_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

drop trigger if exists trg_couples_updated_at on public.couples;
create trigger trg_couples_updated_at
  before update on public.couples
  for each row execute function public.set_updated_at();

drop trigger if exists trg_daily_snapshots_updated_at on public.encrypted_daily_snapshots;
create trigger trg_daily_snapshots_updated_at
  before update on public.encrypted_daily_snapshots
  for each row execute function public.set_updated_at();
