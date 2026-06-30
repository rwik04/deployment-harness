-- Set user context for this script
\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;

-- ============================================================================
-- OAUTH CONNECTORS SECTION
-- ============================================================================
--
-- Persists third-party OAuth connector state (Google/Slack/Microsoft/QuickBooks)
-- across browser sessions and devices. Two concerns are stored separately:
--
--   1. connector_sessions — the OAuth token bundle (access/refresh tokens etc.)
--      is SENSITIVE, so the whole payload is JSON-stringified and stored
--      encrypted in vault.secrets, exactly mirroring the api_secrets pattern in
--      01-profiles.sql.
--   2. connector_prefs — the featureEnabled flag + permission selections are NOT
--      sensitive and outlive a session, so they live in plain columns.
--
-- Depends on the helper functions public.get_user_id()/get_user_role() from
-- 01-profiles.sql and the `vault` schema (created in the init migration-job).
-- This file is re-run idempotently on every ArgoCD sync by app-migration-job, so
-- every statement is guarded (if not exists / create or replace / drop policy).
-- Reference: https://supabase.com/docs/guides/database/vault
-- ============================================================================

-- Dedicated enum for OAuth connector providers. Intentionally separate from
-- public.provider_type (LLM/API-key providers, iterated by list_api_keys()).
do $$
begin
  if not exists (
    select 1 from pg_type
    where typname = 'oauth_provider_type'
      and typnamespace = 'public'::regnamespace
  ) then
    create type public.oauth_provider_type as enum ('google', 'slack', 'microsoft', 'quickbooks', 'tally');
  end if;
end $$;

-- Idempotently add 'tally' for databases whose enum predates the Tally connector.
-- (Tally is not OAuth, but reuses this connector-session store; the type name is
-- historical.)
ALTER TYPE public.oauth_provider_type ADD VALUE IF NOT EXISTS 'tally';

-- Mapping table linking (user, provider) to an encrypted session payload in
-- vault.secrets. Parallel to public.api_secrets.
create table if not exists public.connector_sessions (
  id uuid not null default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  provider public.oauth_provider_type not null,
  vault_secret_id uuid not null references vault.secrets(id) on delete cascade,
  created_at timestamp with time zone not null default current_timestamp,
  updated_at timestamp with time zone not null default current_timestamp,
  constraint connector_sessions_pkey primary key (id),
  constraint connector_sessions_user_provider_unique unique (user_id, provider)
);

create index if not exists connector_sessions_vault_secret_id_idx
  on public.connector_sessions(vault_secret_id);

-- Non-sensitive per-connector preferences (featureEnabled + permission toggles).
create table if not exists public.connector_prefs (
  id uuid not null default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  provider public.oauth_provider_type not null,
  feature_enabled boolean not null default false,
  permissions jsonb not null default '{}'::jsonb,
  created_at timestamp with time zone not null default current_timestamp,
  updated_at timestamp with time zone not null default current_timestamp,
  constraint connector_prefs_pkey primary key (id),
  constraint connector_prefs_user_provider_unique unique (user_id, provider)
);

-- Helper: validate the caller is authenticated and return their user id.
create or replace function public.validate_connector_request(provider public.oauth_provider_type)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  user_id uuid;
begin
  user_id := (select public.get_user_id());
  if user_id is null then
    raise exception 'User must be authenticated';
  end if;
  -- Provider validity is enforced by the enum type.
  return user_id;
end;
$$;

-- Upsert the OAuth session payload (JSON-stringified) into vault for the caller.
-- Mirrors public.set_api_key.
create or replace function public.set_connector_session(
  provider public.oauth_provider_type,
  payload text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
  session_id uuid;
  vault_secret_id uuid;
  secret_name text;
  existing_vault_id uuid;
begin
  current_user_id := public.validate_connector_request(set_connector_session.provider);

  -- The `_connector_` infix keeps this name distinct from api_secrets' vault
  -- secret name (user_id_provider) under vault.secrets' UNIQUE(name) constraint.
  secret_name := current_user_id::text || '_connector_' || set_connector_session.provider;

  select connector_sessions.vault_secret_id into existing_vault_id
  from public.connector_sessions
  where connector_sessions.user_id = current_user_id
    and connector_sessions.provider = set_connector_session.provider;

  if existing_vault_id is not null then
    perform vault.update_secret(
      existing_vault_id,
      set_connector_session.payload,
      secret_name,
      'OAuth session for ' || set_connector_session.provider || ' connector'
    );
    update public.connector_sessions
    set updated_at = now()
    where connector_sessions.user_id = current_user_id
      and connector_sessions.provider = set_connector_session.provider
    returning connector_sessions.id into session_id;
  else
    select vault.create_secret(
      set_connector_session.payload,
      secret_name,
      'OAuth session for ' || set_connector_session.provider || ' connector'
    ) into vault_secret_id;
    insert into public.connector_sessions (user_id, provider, vault_secret_id)
    values (current_user_id, set_connector_session.provider, vault_secret_id)
    returning connector_sessions.id into session_id;
  end if;

  return session_id;
exception
  when others then
    raise exception 'Failed to set connector session: %', SQLERRM;
end;
$$;

-- Return ALL of the caller's connector sessions with decrypted payloads, in one
-- round trip (used to hydrate the browser on login). Owner-only: the user is
-- derived from the JWT, never passed in.
create or replace function public.get_connector_sessions()
returns table(provider text, payload text, updated_at timestamp with time zone)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
begin
  current_user_id := (select public.get_user_id());
  if current_user_id is null then
    raise exception 'User must be authenticated';
  end if;

  return query
  select cs.provider::text, ds.decrypted_secret, cs.updated_at
  from public.connector_sessions cs
  join vault.decrypted_secrets ds on ds.id = cs.vault_secret_id
  where cs.user_id = current_user_id;
exception
  when others then
    raise exception 'Failed to retrieve connector sessions';
end;
$$;

-- Delete the caller's session for a provider (vault secret + mapping row).
create or replace function public.delete_connector_session(provider public.oauth_provider_type)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
  vault_secret_id_to_delete uuid;
  deleted_count int;
begin
  current_user_id := public.validate_connector_request(delete_connector_session.provider);

  select connector_sessions.vault_secret_id into vault_secret_id_to_delete
  from public.connector_sessions
  where connector_sessions.user_id = current_user_id
    and connector_sessions.provider = delete_connector_session.provider;

  if vault_secret_id_to_delete is null then
    return false;
  end if;

  delete from vault.secrets where vault.secrets.id = vault_secret_id_to_delete;

  delete from public.connector_sessions
  where connector_sessions.user_id = current_user_id
    and connector_sessions.provider = delete_connector_session.provider;

  get diagnostics deleted_count = row_count;
  return deleted_count > 0;
end;
$$;

-- Upsert the caller's preferences for a provider.
create or replace function public.set_connector_prefs(
  provider public.oauth_provider_type,
  feature_enabled boolean,
  permissions jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
  prefs_id uuid;
begin
  current_user_id := public.validate_connector_request(set_connector_prefs.provider);

  insert into public.connector_prefs (user_id, provider, feature_enabled, permissions)
  values (
    current_user_id,
    set_connector_prefs.provider,
    set_connector_prefs.feature_enabled,
    coalesce(set_connector_prefs.permissions, '{}'::jsonb)
  )
  on conflict on constraint connector_prefs_user_provider_unique
  do update set
    feature_enabled = excluded.feature_enabled,
    permissions = excluded.permissions,
    updated_at = now()
  returning connector_prefs.id into prefs_id;

  return prefs_id;
end;
$$;

-- Return ALL of the caller's connector preferences.
create or replace function public.get_connector_prefs()
returns table(provider text, feature_enabled boolean, permissions jsonb, updated_at timestamp with time zone)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
begin
  current_user_id := (select public.get_user_id());
  if current_user_id is null then
    raise exception 'User must be authenticated';
  end if;

  return query
  select cp.provider::text, cp.feature_enabled, cp.permissions, cp.updated_at
  from public.connector_prefs cp
  where cp.user_id = current_user_id;
end;
$$;

-- Delete the caller's preferences for a provider.
create or replace function public.delete_connector_prefs(provider public.oauth_provider_type)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
  deleted_count int;
begin
  current_user_id := public.validate_connector_request(delete_connector_prefs.provider);

  delete from public.connector_prefs
  where connector_prefs.user_id = current_user_id
    and connector_prefs.provider = delete_connector_prefs.provider;

  get diagnostics deleted_count = row_count;
  return deleted_count > 0;
end;
$$;

-- ============================================================================
-- RLS — users can only access their own rows; service_role bypasses.
-- Drop-then-create so re-running the migration job is clean (no "already exists").
-- ============================================================================
alter table public.connector_sessions enable row level security;
alter table public.connector_prefs enable row level security;

drop policy if exists "Users can view own connector sessions, service_role views all" on public.connector_sessions;
drop policy if exists "Users can create own connector sessions, service_role creates all" on public.connector_sessions;
drop policy if exists "Users can update own connector sessions, service_role updates all" on public.connector_sessions;
drop policy if exists "Users can delete own connector sessions, service_role deletes all" on public.connector_sessions;
drop policy if exists "Users can view own connector prefs, service_role views all" on public.connector_prefs;
drop policy if exists "Users can create own connector prefs, service_role creates all" on public.connector_prefs;
drop policy if exists "Users can update own connector prefs, service_role updates all" on public.connector_prefs;
drop policy if exists "Users can delete own connector prefs, service_role deletes all" on public.connector_prefs;

create policy "Users can view own connector sessions, service_role views all"
  on public.connector_sessions for select
  using ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');
create policy "Users can create own connector sessions, service_role creates all"
  on public.connector_sessions for insert
  with check ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');
create policy "Users can update own connector sessions, service_role updates all"
  on public.connector_sessions for update
  using ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role')
  with check ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');
create policy "Users can delete own connector sessions, service_role deletes all"
  on public.connector_sessions for delete
  using ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

create policy "Users can view own connector prefs, service_role views all"
  on public.connector_prefs for select
  using ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');
create policy "Users can create own connector prefs, service_role creates all"
  on public.connector_prefs for insert
  with check ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');
create policy "Users can update own connector prefs, service_role updates all"
  on public.connector_prefs for update
  using ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role')
  with check ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');
create policy "Users can delete own connector prefs, service_role deletes all"
  on public.connector_prefs for delete
  using ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');
-- PostgREST schema-cache reload is handled centrally by 99-pgrst_reload.sql,
-- which app-migration-job runs after every app schema file.
