-- =============================================================================
-- 绿了么 (LvLeMe) — Local Vanilla PostgreSQL Auth & Realtime Stub (Dev Only)
-- =============================================================================
-- Mounted at `/docker-entrypoint-initdb.d/0000_dev_auth_stub.sql` before
-- `0001_init_schema.sql`..`0003_security_hardening_and_live_state.sql` so
-- `docker compose -f docker-compose.selfhost.yml up -d` boots cleanly on plain
-- `postgres:16-alpine` without requiring the full Supabase GoTrue/Realtime stack.
-- =============================================================================

create extension if not exists "pgcrypto";

-- Supabase-compatible roles
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin noinherit bypassrls;
  end if;
end $$;

-- Minimal `auth` schema, `auth.users`, and `auth.uid()` stub
create schema if not exists auth;

create table if not exists auth.users (
  id uuid primary key default gen_random_uuid(),
  email text,
  created_at timestamptz not null default now()
);

create or replace function auth.uid()
returns uuid
language plpgsql
stable
as $$
declare
  v_sub text;
  v_claims text;
begin
  v_sub := nullif(current_setting('request.jwt.claim.sub', true), '');
  if v_sub is null then
    v_claims := nullif(current_setting('request.jwt.claims', true), '');
    if v_claims is not null then
      v_sub := nullif(v_claims::jsonb ->> 'sub', '');
    end if;
  end if;
  if v_sub is null then
    return null;
  end if;
  return v_sub::uuid;
exception when others then
  return null;
end;
$$;

grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;

-- Placeholder Realtime publication consumed by 0002 & 0003 migrations
do $$
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;
end $$;
