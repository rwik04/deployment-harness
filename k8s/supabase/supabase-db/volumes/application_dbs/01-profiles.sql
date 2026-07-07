-- Set user context for this script
\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;

-- ============================================================================
-- PROFILES SECTION
-- ============================================================================

-- Profiles table with profile-specific fields
-- Auth data is accessed via JOIN with auth.users when needed
create table profiles (
  -- Primary key referencing auth.users
  id uuid references auth.users(id) on delete cascade not null,
  avatar_url text,
  bio text,
  default_model text,

  -- Token-counter daily budget (see application_dbs/17-token_usage.sql)
  daily_token_budget integer not null default 1000000,
  budget_enforcement text not null default 'soft',

  -- Notification preferences (merged from user_settings)
  email_notifications_enabled boolean not null default true,
  push_notifications_enabled  boolean not null default true,

  created_at timestamp with time zone default now(),
  updated_at timestamp with time zone default now(),

  primary key (id)
);

-- Add validation constraints
alter table profiles add constraint bio_length
  check (bio is null or char_length(bio) <= 100);
alter table profiles add constraint profiles_budget_enforcement_check
  check (budget_enforcement in ('soft', 'hard'));

-- Helper function to get user role (evaluated once, avoids re-evaluation per row)
create or replace function public.get_user_role()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return (auth.jwt())->>'role';
end;
$$;

-- Helper function to get user ID (evaluated once, avoids re-evaluation per row)
-- Marked as stable for caching in RLS policies and queries
create or replace function public.get_user_id()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return (select auth.uid());
end;
$$;

-- Function to automatically create a profile when a new user signs up
-- Notification preferences are included with default values (true for both)
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email_notifications_enabled, push_notifications_enabled)
  values (new.id, true, true);
  return new;
end;
$$;

-- Function to update updated_at timestamp on any profile update
create or replace function public.handle_profile_update_timestamp()
returns trigger
security definer
set search_path = ''
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Create trigger to auto-create profile on user signup
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Create trigger to update timestamp on any profile update
drop trigger if exists on_profile_updated_timestamp on public.profiles;
create trigger on_profile_updated_timestamp
  before update on public.profiles
  for each row
  execute function public.handle_profile_update_timestamp();

-- Enable Row Level Security on profiles table
alter table profiles enable row level security;

-- RLS Policies for profiles table
-- Using (select auth.uid()) and helper function to avoid re-evaluation for each row (performance optimization)

-- SELECT policy (users see own profile, service_role sees all)
create policy "Profiles select policy"
  on profiles for select
  using ( 
    (select public.get_user_id()) = id 
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy (users insert own profile, service_role can insert for triggers)
create policy "Profiles insert policy"
  on profiles for insert
  with check ( 
    (select public.get_user_id()) = id 
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy (users update own profile, service_role can update all)
create policy "Profiles update policy"
  on profiles for update
  using ( 
    (select public.get_user_id()) = id 
    OR (select public.get_user_role()) = 'service_role'
  )
  with check ( 
    (select public.get_user_id()) = id 
    OR (select public.get_user_role()) = 'service_role'
  );

-- Performance indexes for better query performance
-- Index on profiles.avatar_url for faster lookups (partial index for non-null values)
create index if not exists profiles_avatar_url_idx 
  on profiles(avatar_url) 
  where avatar_url is not null;
-- ============================================================================
-- STORAGE SECTION
-- ============================================================================

-- Helper function to extract file path from avatar_url
-- Handles formats like:
--   /storage/v1/object/public/avatars/{user_id}.jpg
--   /storage/v1/object/sign/avatars/{user_id}.jpg?token=...
--   avatars/{user_id}.jpg
--   {user_id}.jpg
-- FIXED: Also strips query parameters from signed URLs
create or replace function public.extract_avatar_path(avatar_url text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case 
    when avatar_url is null then null
    else regexp_replace(
      regexp_replace(avatar_url, '^.*/(storage/v1/object/(public|sign)/)?avatars?/|^.*/', '', 'gi'),
      '\?.*$', '', 'g'  -- Strip query parameters (e.g., ?token=...)
    )
  end;
$$;

-- Function to delete old avatar when profile is updated with new avatar
-- Handles both: avatar replacement (old URL -> new URL) and avatar deletion (old URL -> NULL)
create or replace function public.handle_profile_avatar_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_file_path text;
  new_file_path text;
  user_id_pattern text;
begin
  -- Only proceed if avatar_url changed and old one exists
  if old.avatar_url is distinct from new.avatar_url and old.avatar_url is not null then
    -- Extract old and new file paths
    old_file_path := public.extract_avatar_path(old.avatar_url);
    new_file_path := public.extract_avatar_path(new.avatar_url);
    user_id_pattern := old.id::text;
    
    -- Single DELETE with optimized pattern matching
    -- Use exact match first (fastest), then pattern match only if needed
    -- FIXED: Explicitly handle avatar deletion (when new.avatar_url is NULL)
    -- When new.avatar_url is NULL, delete the old file
    -- When new.avatar_url has a value, delete old file but exclude the new one
    delete from storage.objects
    where bucket_id = 'avatars'
      and (
        -- Exact match on extracted file path (most common case)
        (old_file_path is not null and old_file_path != '' and name = old_file_path)
        -- Fallback: pattern match by user_id if path extraction failed or returned empty
        or (old_file_path is null or old_file_path = '' and name like user_id_pattern || '%')
      )
      -- Exclude the new file from deletion (only if new avatar exists and is different)
      -- If new.avatar_url is NULL (deletion case), new_file_path will be NULL, so this allows deletion
      and (
        new_file_path is null 
        or new_file_path = ''
        or (new_file_path is not null and new_file_path != '' and name != new_file_path)
      );
  end if;
  
  return new;
end;
$$;

-- Function to delete avatar file from storage when profile is deleted
-- Optimized: Prefer exact match over pattern matching for better performance
create or replace function public.handle_profile_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  file_path text;
  user_id_pattern text;
begin
  -- Only proceed if avatar_url exists
  if old.avatar_url is not null then
    -- Extract file path from avatar_url
    file_path := public.extract_avatar_path(old.avatar_url);
    user_id_pattern := old.id::text;
    
    -- Single DELETE with optimized pattern matching
    -- Use exact match first (fastest), then pattern match only if needed
    delete from storage.objects
    where bucket_id = 'avatars'
      and (
        (file_path is not null and file_path != '' and name = file_path)
        or (file_path is null or file_path = '' and name like user_id_pattern || '%')
      );
  end if;
  
  return old;
end;
$$;

-- Create trigger to delete old avatar when profile is updated
drop trigger if exists on_profile_avatar_updated on public.profiles;
create trigger on_profile_avatar_updated
  before update on public.profiles
  for each row 
  when (old.avatar_url is distinct from new.avatar_url)
  execute function public.handle_profile_avatar_update();

-- Create trigger to delete avatar on profile deletion
drop trigger if exists on_profile_deleted on public.profiles;
create trigger on_profile_deleted
  before delete on public.profiles
  for each row execute function public.handle_profile_delete();

-- Set up Storage bucket
-- Note: Storage bucket configuration (file_size_limit, allowed_mime_types, etc.)
-- is managed through Supabase Storage API or dashboard, not directly in the buckets table
-- The buckets table only stores: id, name, owner, created_at, updated_at
insert into storage.buckets (
  id, 
  name
)
values (
  'avatars', 
  'avatars'
)
on conflict (id) do update
set 
  name = excluded.name,
  updated_at = now();

-- Index on storage.objects for faster RLS policy evaluation
create index if not exists storage_objects_bucket_name_idx 
  on storage.objects(bucket_id, name) 
  where bucket_id = 'avatars';

-- Helper function to check if file belongs to current user
-- Files must be named with user ID: {user_id}.jpg, {user_id}/avatar.jpg, etc.
-- Examples: 550e8400-e29b-41d4-a716-446655440000.jpg
-- Optimized: Reduced pattern checks, removed leading wildcard pattern for better index usage
create or replace function public.is_own_avatar_file(file_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  user_uuid text;
  user_role text;
  file_base text;
begin
  -- Get role first - if service_role, allow all (early return optimization)
  user_role := (select (auth.jwt())->>'role');
  if user_role = 'service_role' then
    return true;
  end if;
  
  -- Only get user_id if not service_role
  user_uuid := (select public.get_user_id())::text;
  if user_uuid is null then
    return false;
  end if;
  
  -- Optimized pattern matching - check most common patterns first
  -- Exact match first (fastest)
  if file_name = user_uuid then
    return true;
  end if;
  
  -- Extract base name (before first dot or slash) for efficient comparison
  file_base := split_part(split_part(file_name, '/', -1), '.', 1);
  if file_base = user_uuid then
    return true;
  end if;
  
  -- Pattern matches (ordered by frequency) - no leading wildcards for index usage
  return (
    file_name like user_uuid || '.%'  -- Most common: {uuid}.jpg
    or file_name like user_uuid || '/%'  -- Second: {uuid}/file.jpg
    or file_name like 'avatars/' || user_uuid || '.%'  -- Full path with extension
    or file_name like 'avatars/' || user_uuid || '/%'  -- Full path with subdirectory
  );
end;
$$;
-- RLS Policies for storage.objects (avatars bucket)
-- Enable RLS on storage.objects if not already enabled
alter table storage.objects enable row level security;

-- SELECT policy: Users can only access their own avatar, service_role can access all
create policy "Users can view own avatar, service_role views all"
  on storage.objects for select
  using ( 
    bucket_id = 'avatars' 
    AND (
      public.is_own_avatar_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );

-- INSERT policy: Users can only upload their own avatar (one file per user)
-- File must be named with their user ID,
create policy "Users can upload own avatar only, service_role uploads all"
  on storage.objects for insert
  with check ( 
    bucket_id = 'avatars' 
    AND (
      public.is_own_avatar_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );

-- UPDATE policy: Users can only update their own avatar
-- File must be named with their user ID
create policy "Users can update own avatar only, service_role updates all"
  on storage.objects for update
  using ( 
    bucket_id = 'avatars' 
    AND (
      public.is_own_avatar_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  )
  with check ( 
    bucket_id = 'avatars' 
    AND (
      public.is_own_avatar_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );

-- DELETE policy: Users can delete their own avatar, service_role can delete all
create policy "Users can delete own avatar, service_role deletes all"
  on storage.objects for delete
  using ( 
    bucket_id = 'avatars' 
    AND (
      public.is_own_avatar_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );

-- ============================================================================
-- API KEYS MANAGEMENT SECTION
-- ============================================================================
-- 
-- SECURITY MODEL (per Supabase Vault documentation):
-- 1. Secrets are encrypted using Authenticated Encryption with Associated Data (AEAD)
-- 2. Encryption keys are managed by Supabase and stored separately from data
-- 3. Secrets remain encrypted on disk and in backups
-- 4. Decryption happens on-the-fly via vault.decrypted_secrets view
-- 5. Access to vault.decrypted_secrets is restricted - only through security definer functions
-- 6. All functions use 'security definer' with 'set search_path = ''' to prevent search_path attacks
-- 7. RLS policies ensure users can only access their own secrets
-- 
-- Reference: https://supabase.com/docs/guides/database/vault
--
-- Create provider type enum to avoid hardcoding provider names
do $$
begin
  if not exists (select 1 from pg_type where typname = 'provider_type' and typnamespace = 'public'::regnamespace) then
    create type public.provider_type as enum ('openai', 'anthropic', 'gemini', 'groq', 'tavily', 'exa', 'polygon', 'excel');
  end if;
end $$;

alter type public.provider_type add value if not exists 'gemini';
alter type public.provider_type add value if not exists 'exa';
alter type public.provider_type add value if not exists 'excel';

-- Create api_secrets mapping table to link users/providers to vault secrets
-- This table stores metadata and references to encrypted secrets in vault.secrets
-- The actual encrypted secrets are stored in vault.secrets using vault.create_secret()
create table if not exists public.api_secrets (
  id uuid not null default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  provider public.provider_type not null,
  vault_secret_id uuid not null references vault.secrets(id) on delete cascade,
  created_at timestamp with time zone not null default current_timestamp,
  updated_at timestamp with time zone not null default current_timestamp,
  constraint api_secrets_pkey primary key (id),
  constraint api_secrets_user_provider_unique unique (user_id, provider)
);

-- Helper function to validate user and provider
-- Used by set_api_key, get_api_key, and delete_api_key to reduce duplication
create or replace function public.validate_api_key_request(provider public.provider_type)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  user_id uuid;
begin
  -- Get current user (using cached helper function)
  user_id := (select public.get_user_id());
  
  if user_id is null then
    raise exception 'User must be authenticated';
  end if;
  
  -- Provider validation is handled by the enum type, no need for explicit check
  return user_id;
end;
$$;

-- Function to set an API key for the current user
-- Uses vault.create_secret() for proper encryption as per Supabase Vault documentation
-- Reference: https://supabase.com/docs/guides/database/vault
-- Security: All functions use security definer with search_path = '' to prevent search_path attacks
create or replace function public.set_api_key(
  provider public.provider_type,
  api_key text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
  secret_id uuid;
  vault_secret_id uuid;
  secret_name text;
  existing_vault_id uuid;
  orphaned_vault_id uuid;
begin
  -- Validate user and provider - FIXED: Use qualified parameter name
  current_user_id := public.validate_api_key_request(set_api_key.provider);
  
  -- Create unique name for the vault secret: user_id_provider
  -- This name is used for identification but vault.secrets has a unique constraint on name
  -- FIXED: Use qualified parameter name
  secret_name := current_user_id::text || '_' || set_api_key.provider;
  
  -- Check if secret already exists for this user/provider in our mapping table
  -- FIXED: Use qualified parameter name to avoid ambiguity with column name
  select api_secrets.vault_secret_id into existing_vault_id
  from public.api_secrets
  where api_secrets.user_id = current_user_id
    and api_secrets.provider = set_api_key.provider;
  
  if existing_vault_id is not null then
    -- Update existing secret using vault.update_secret()
    -- This re-encrypts the secret with a new nonce
    -- FIXED: Use qualified parameter name
    perform vault.update_secret(
      existing_vault_id,
      set_api_key.api_key,
      secret_name,
      'API key for ' || set_api_key.provider || ' provider'
    );
    
    -- Update the mapping table timestamp
    -- FIXED: Use qualified parameter name to avoid ambiguity with column name
    update public.api_secrets
    set updated_at = now()
    where api_secrets.user_id = current_user_id
      and api_secrets.provider = set_api_key.provider
    returning api_secrets.id into secret_id;
  else
    -- Recover a vault secret that exists by name but lost its api_secrets
    -- mapping. Without this, vault.create_secret() raises secrets_name_idx.
    select vault.secrets.id into orphaned_vault_id
      from vault.secrets
      where vault.secrets.name = secret_name;

    if orphaned_vault_id is not null then
      perform vault.update_secret(
        orphaned_vault_id,
        set_api_key.api_key,
        secret_name,
        'API key for ' || set_api_key.provider || ' provider'
      );

      insert into public.api_secrets (user_id, provider, vault_secret_id)
      values (current_user_id, set_api_key.provider, orphaned_vault_id)
      on conflict on constraint api_secrets_user_provider_unique
      do update set
        vault_secret_id = excluded.vault_secret_id,
        updated_at = now()
      returning api_secrets.id into secret_id;
    else
      -- Create new encrypted secret using vault.create_secret()
      -- This automatically encrypts the secret and stores it in vault.secrets
      -- Note: vault.create_secret() handles encryption, nonce generation, and key management
      -- FIXED: Use qualified parameter name
      select vault.create_secret(
        set_api_key.api_key,
        secret_name,
        'API key for ' || set_api_key.provider || ' provider'
      ) into vault_secret_id;

      -- Insert mapping record
      -- FIXED: Use qualified parameter name
      insert into public.api_secrets (user_id, provider, vault_secret_id)
      values (current_user_id, set_api_key.provider, vault_secret_id)
      returning id into secret_id;
    end if;
  end if;
  
  return secret_id;
exception
  when others then
    -- Re-raise with context for debugging (in production, you might want to log this)
    raise exception 'Failed to set API key: %', SQLERRM;
end;
$$;

-- Function to get an API key for the current user
-- Uses vault.decrypted_secrets view to automatically decrypt the secret
-- Reference: https://supabase.com/docs/guides/database/vault
-- Security: Access to vault.decrypted_secrets is restricted - only accessible through this function
-- Optimized: Single JOIN query instead of two separate queries for better performance
create or replace function public.get_api_key(provider public.provider_type)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
  api_key text;
begin
  -- Validate user and provider - FIXED: Use qualified parameter name
  current_user_id := public.validate_api_key_request(get_api_key.provider);
  
  -- Optimized: Single query with JOIN to get decrypted secret directly
  -- RLS ensures users can only access their own secrets
  -- FIXED: Use qualified parameter name to avoid ambiguity with column name
  select ds.decrypted_secret into api_key
  from public.api_secrets s
  join vault.decrypted_secrets ds on ds.id = s.vault_secret_id
  where s.user_id = current_user_id
    and s.provider = get_api_key.provider;
  
  return api_key;
exception
  when others then
    -- Don't expose internal errors to prevent information leakage
    raise exception 'Failed to retrieve API key';
end;
$$;

-- Function to delete an API key for the current user
-- Deletes from both vault.secrets and api_secrets mapping table
create or replace function public.delete_api_key(provider public.provider_type)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
  provider_name text;
  vault_secret_id_to_delete uuid;
  deleted_count int;
begin
  -- Validate user and provider - FIXED: Use qualified parameter name
  current_user_id := public.validate_api_key_request(delete_api_key.provider);
  -- FIXED: Use qualified parameter name
  provider_name := delete_api_key.provider;
  
  -- Get the vault_secret_id before deleting from api_secrets
  -- FIXED: Use explicit column name to avoid ambiguity
  select api_secrets.vault_secret_id into vault_secret_id_to_delete
  from public.api_secrets
  where api_secrets.user_id = current_user_id
    and api_secrets.provider = provider_name;
  
  -- If no record found, return false
  if vault_secret_id_to_delete is null then
    return false;
  end if;
  
  -- Delete from vault.secrets first
  delete from vault.secrets
  where vault.secrets.id = vault_secret_id_to_delete;
  
  -- Delete the mapping record from api_secrets
  -- This will now succeed since we've already deleted the vault secret
  -- FIXED: Use explicit column name to avoid ambiguity
  delete from public.api_secrets
  where api_secrets.user_id = current_user_id
    and api_secrets.provider = provider_name;
  
  get diagnostics deleted_count = row_count;
  return deleted_count > 0;
end;
$$;

-- Function to get all API keys for the current user (returns provider names only, not keys)
create or replace function public.list_api_keys()
returns table(provider text, has_key boolean, created_at timestamp with time zone, updated_at timestamp with time zone)
language plpgsql
security definer
set search_path = ''
as $$
declare
  current_user_id uuid;
begin
  -- Get current user (using cached helper function)
  current_user_id := (select public.get_user_id());
  
  if current_user_id is null then
    raise exception 'User must be authenticated';
  end if;
  
  -- Return list of providers with their key status
  -- FIXED: Use current_user_id variable to avoid ambiguity with api_secrets.user_id column
  return query
  select 
    p.provider::text,
    case when s.id is not null then true else false end as has_key,
    s.created_at,
    s.updated_at
  from unnest(enum_range(NULL::public.provider_type)) as p(provider)
  left join public.api_secrets s on s.user_id = current_user_id and s.provider = p.provider;
end;
$$;

-- Note: The unique constraint on (user_id, provider) automatically creates an index
-- No explicit index needed - PostgreSQL creates one automatically for unique constraints

-- Index on vault_secret_id for faster joins with vault.decrypted_secrets
create index if not exists api_secrets_vault_secret_id_idx 
  on public.api_secrets(vault_secret_id);

-- Enable RLS on public.api_secrets
alter table public.api_secrets enable row level security;

-- RLS Policies for public.api_secrets
-- Users can only access their own API keys
-- Note: The actual encrypted secrets in vault.secrets are protected by Vault's own security

-- SELECT policy: Users can only view their own secret mappings
create policy "Users can view own api secrets, service_role views all"
  on public.api_secrets for select
  using ( 
    (select public.get_user_id()) = user_id 
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: Users can only create their own secret mappings
create policy "Users can create own api secrets, service_role creates all"
  on public.api_secrets for insert
  with check ( 
    (select public.get_user_id()) = user_id 
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: Users can only update their own secret mappings
create policy "Users can update own api secrets, service_role updates all"
  on public.api_secrets for update
  using ( 
    (select public.get_user_id()) = user_id 
    OR (select public.get_user_role()) = 'service_role'
  )
  with check ( 
    (select public.get_user_id()) = user_id 
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: Users can only delete their own secret mappings
create policy "Users can delete own api secrets, service_role deletes all"
  on public.api_secrets for delete
  using ( 
    (select public.get_user_id()) = user_id 
    OR (select public.get_user_role()) = 'service_role'
  );
