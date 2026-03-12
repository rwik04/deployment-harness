-- Set user context for this script
\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;

-- ============================================================================
-- FILES SECTION
-- ============================================================================

-- Ensure helper functions exist (they should be created in profiles.sql, but adding as safety)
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

-- User files table to store file metadata
create table if not exists public.user_files (
  -- Primary key
  id uuid default gen_random_uuid() primary key,
  
  -- Foreign key to auth.users
  user_id uuid references auth.users(id) on delete cascade not null,
  
  -- File information
  file_name text not null,  -- Original filename
  display_name text not null,  -- User-friendly name (editable)
  file_type text not null,  -- MIME type (e.g., 'application/pdf', 'text/csv')
  file_size bigint not null,  -- Size in bytes
  storage_path text not null,  -- Path in storage bucket: {user_id}/{file_id}.{ext}
  
  -- Timestamps
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,
  
  -- Constraints
  constraint file_size_positive check (file_size > 0),
  constraint display_name_length check (char_length(display_name) > 0 and char_length(display_name) <= 255),
  constraint file_name_length check (char_length(file_name) > 0 and char_length(file_name) <= 255)
);

-- Indexes for performance
create index if not exists user_files_user_id_idx on public.user_files(user_id);
create index if not exists user_files_file_type_idx on public.user_files(file_type);
create index if not exists user_files_created_at_idx on public.user_files(created_at desc);

-- Function to update updated_at timestamp
create or replace function public.handle_user_file_update_timestamp()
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

-- Trigger to update timestamp on file update
drop trigger if exists on_user_file_updated_timestamp on public.user_files;
create trigger on_user_file_updated_timestamp
  before update on public.user_files
  for each row
  execute function public.handle_user_file_update_timestamp();

-- Enable Row Level Security
alter table public.user_files enable row level security;


-- Drop existing policies if they exist (for idempotency)
drop policy if exists "Users can view own files, service_role views all" on public.user_files;
drop policy if exists "Users can insert own files, service_role inserts all" on public.user_files;
drop policy if exists "Users can update own files, service_role updates all" on public.user_files;
drop policy if exists "Users can delete own files, service_role deletes all" on public.user_files;

-- SELECT policy: Users can only see their own files
create policy "Users can view own files, service_role views all"
  on public.user_files for select
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: Users can only insert their own files
create policy "Users can insert own files, service_role inserts all"
  on public.user_files for insert
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: Users can only update their own files
create policy "Users can update own files, service_role updates all"
  on public.user_files for update
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: Users can only delete their own files
create policy "Users can delete own files, service_role deletes all"
  on public.user_files for delete
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- STORAGE SECTION
-- ============================================================================

-- Helper function to extract file path from storage URL
-- Handles formats like:
--   /storage/v1/object/public/user-files/{user_id}/{file_id}.pdf
--   /storage/v1/object/sign/user-files/{user_id}/{file_id}.pdf?token=...
--   user-files/{user_id}/{file_id}.pdf
--   {user_id}/{file_id}.pdf
create or replace function public.extract_file_path(storage_path text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case 
    when storage_path is null then null
    else regexp_replace(
      regexp_replace(storage_path, '^.*user-files?/', '', 'gi'),
      '\?.*$', '', 'g'  -- Strip query parameters (e.g., ?token=...)
    )
  end;
$$;

-- Helper function to check if file belongs to current user
-- Files are stored as: {user_id}/{file_id}.{extension}
-- Security: Validates file path belongs to user, prevents path traversal attacks
create or replace function public.is_own_file(file_path text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  user_uuid text;
  user_role text;
  path_parts text[];
  first_part text;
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
  
  -- Security: Prevent path traversal attacks by checking for .. or absolute paths
  if file_path is null or file_path = '' then
    return false;
  end if;
  
  -- Check for path traversal attempts
  if file_path like '%..%' or file_path like '/%' or file_path like '\%' then
    return false;
  end if;
  
  -- Split path and check first component matches user_id
  -- This prevents bypassing with paths like "other_user_id/../user_id/file"
  path_parts := string_to_array(file_path, '/');
  
  -- Must have at least one part (user_id)
  if array_length(path_parts, 1) < 1 then
    return false;
  end if;
  
  -- First part must exactly match user_id (no path traversal)
  first_part := path_parts[1];
  if first_part != user_uuid then
    return false;
  end if;
  
  -- Path is valid and belongs to user
  return true;
end;
$$;

-- Function to delete file from storage when file record is deleted
create or replace function public.handle_user_file_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  file_path text;
begin
  -- Only proceed if storage_path exists
  if old.storage_path is not null then
    -- Extract file path from storage_path
    file_path := public.extract_file_path(old.storage_path);
    
    -- Delete from storage.objects
    if file_path is not null and file_path != '' then
      delete from storage.objects
      where bucket_id = 'user-files'
        and name = file_path;
    end if;
  end if;
  
  return old;
end;
$$;

-- Create trigger to delete file from storage when file record is deleted
drop trigger if exists on_user_file_deleted on public.user_files;
create trigger on_user_file_deleted
  before delete on public.user_files
  for each row
  execute function public.handle_user_file_delete();

-- Set up Storage bucket for user files
insert into storage.buckets (
  id, 
  name
)
values (
  'user-files', 
  'user-files'
)
on conflict (id) do update
set 
  name = excluded.name,
  updated_at = now();

-- Index on storage.objects for faster RLS policy evaluation
create index if not exists storage_objects_user_files_bucket_name_idx 
  on storage.objects(bucket_id, name) 
  where bucket_id = 'user-files';

-- RLS Policies for storage.objects (user-files bucket)
-- Note: RLS is already enabled on storage.objects in profiles.sql
-- Drop existing policies if they exist (for idempotency)
drop policy if exists "Users can view own user files, service_role views all" on storage.objects;
drop policy if exists "Users can upload own user files only, service_role uploads all" on storage.objects;
drop policy if exists "Users can update own user files only, service_role updates all" on storage.objects;
drop policy if exists "Users can delete own user files, service_role deletes all" on storage.objects;

-- SELECT policy: Users can only access their own files
create policy "Users can view own user files, service_role views all"
  on storage.objects for select
  using ( 
    bucket_id = 'user-files' 
    AND (
      public.is_own_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );

-- INSERT policy: Users can only upload their own files
-- File must be in their user_id folder
create policy "Users can upload own user files only, service_role uploads all"
  on storage.objects for insert
  with check ( 
    bucket_id = 'user-files' 
    AND (
      public.is_own_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );

-- UPDATE policy: Users can only update their own files
create policy "Users can update own user files only, service_role updates all"
  on storage.objects for update
  using ( 
    bucket_id = 'user-files' 
    AND (
      public.is_own_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  )
  with check ( 
    bucket_id = 'user-files' 
    AND (
      public.is_own_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );

-- DELETE policy: Users can delete their own files, service_role can delete all
create policy "Users can delete own user files, service_role deletes all"
  on storage.objects for delete
  using ( 
    bucket_id = 'user-files' 
    AND (
      public.is_own_file(name)
      OR (select public.get_user_role()) = 'service_role'
    )
  );
