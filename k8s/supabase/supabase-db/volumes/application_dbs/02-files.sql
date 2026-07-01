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

-- Canonical editor state for cloud-based document and spreadsheet editing.
-- The binary/object in storage remains the downloadable/exportable artifact,
-- while this table stores the structured editor model that powers the UI.
create table if not exists public.file_editor_states (
  file_id uuid primary key references public.user_files(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade not null,
  editor_kind text not null,
  source_format text not null,
  content jsonb not null default '{}'::jsonb,
  metadata jsonb not null default '{}'::jsonb,
  version bigint not null default 1,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,

  constraint file_editor_states_editor_kind_check
    check (editor_kind in ('document', 'spreadsheet')),
  constraint file_editor_states_source_format_length
    check (char_length(source_format) > 0 and char_length(source_format) <= 50),
  constraint file_editor_states_metadata_object
    check (jsonb_typeof(metadata) = 'object'),
  constraint file_editor_states_content_container
    check (jsonb_typeof(content) in ('object', 'array'))
);

-- Immutable version snapshots for document/spreadsheet history.
-- These rows back "Version history" style browsing, restore, naming, and copy flows.
create table if not exists public.file_editor_versions (
  id uuid default gen_random_uuid() primary key,
  file_id uuid not null references public.user_files(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade not null,
  editor_kind text not null,
  source_format text not null,
  editor_version bigint not null,
  snapshot_kind text not null,
  content jsonb,
  metadata jsonb not null default '{}'::jsonb,
  storage_path text,
  file_size bigint,
  version_name text,
  restored_from_version_id uuid references public.file_editor_versions(id) on delete set null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,

  constraint file_editor_versions_editor_kind_check
    check (editor_kind in ('document', 'spreadsheet')),
  constraint file_editor_versions_snapshot_kind_check
    check (snapshot_kind in ('import', 'save', 'restore', 'copy', 'manual')),
  constraint file_editor_versions_source_format_length
    check (char_length(source_format) > 0 and char_length(source_format) <= 50),
  constraint file_editor_versions_metadata_object
    check (jsonb_typeof(metadata) = 'object'),
  constraint file_editor_versions_content_container
    check (content is null or jsonb_typeof(content) in ('object', 'array')),
  constraint file_editor_versions_file_size_positive
    check (file_size is null or file_size >= 0),
  constraint file_editor_versions_version_name_length
    check (version_name is null or (char_length(version_name) > 0 and char_length(version_name) <= 255)),
  constraint file_editor_versions_unique_version
    unique (file_id, editor_version)
);

-- Canonical document ingestion derivatives for agent/RAG consumption.
-- Originals stay in user_files; Markdown/JSON outputs are generated artifacts.
create table if not exists public.file_ingestions (
  id uuid default gen_random_uuid() primary key,
  file_id uuid not null references public.user_files(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade not null,
  parser text not null default 'docling',
  parser_version text not null,
  status text not null,
  source_hash text not null,
  source_file_name text not null,
  source_file_type text,
  source_file_size bigint,
  content_hash text,
  markdown_storage_path text,
  json_storage_path text,
  markdown_bytes bigint,
  json_bytes bigint,
  metadata jsonb not null default '{}'::jsonb,
  error text,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,

  constraint file_ingestions_status_check
    check (status in ('processing', 'completed', 'failed')),
  constraint file_ingestions_metadata_object
    check (jsonb_typeof(metadata) = 'object'),
  constraint file_ingestions_source_file_size_positive
    check (source_file_size is null or source_file_size >= 0),
  constraint file_ingestions_markdown_bytes_positive
    check (markdown_bytes is null or markdown_bytes >= 0),
  constraint file_ingestions_json_bytes_positive
    check (json_bytes is null or json_bytes >= 0),
  constraint file_ingestions_source_unique
    unique (user_id, file_id, source_hash, parser, parser_version)
);

-- Indexes for performance
create index if not exists user_files_user_id_idx on public.user_files(user_id);
create index if not exists user_files_file_type_idx on public.user_files(file_type);
create index if not exists user_files_created_at_idx on public.user_files(created_at desc);
create index if not exists file_editor_states_user_id_idx on public.file_editor_states(user_id);
create index if not exists file_editor_states_editor_kind_idx on public.file_editor_states(editor_kind);
create index if not exists file_editor_states_updated_at_idx on public.file_editor_states(updated_at desc);
create index if not exists file_editor_versions_user_id_idx on public.file_editor_versions(user_id);
create index if not exists file_editor_versions_file_id_created_at_idx on public.file_editor_versions(file_id, created_at desc);
create index if not exists file_editor_versions_editor_kind_idx on public.file_editor_versions(editor_kind);
create index if not exists file_editor_versions_editor_version_idx on public.file_editor_versions(file_id, editor_version desc);
create index if not exists file_ingestions_user_file_updated_idx on public.file_ingestions(user_id, file_id, updated_at desc);
create index if not exists file_ingestions_source_hash_idx on public.file_ingestions(user_id, file_id, source_hash);
create index if not exists file_ingestions_status_idx on public.file_ingestions(status);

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

create or replace function public.handle_file_editor_state_update()
returns trigger
security definer
set search_path = ''
language plpgsql
as $$
begin
  new.updated_at := now();
  if tg_op = 'UPDATE' then
    new.version := old.version + 1;
  end if;
  return new;
end;
$$;

create or replace function public.handle_file_editor_version_update_timestamp()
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

create or replace function public.handle_file_ingestion_update_timestamp()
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

drop trigger if exists on_file_editor_state_updated_timestamp on public.file_editor_states;
create trigger on_file_editor_state_updated_timestamp
  before update on public.file_editor_states
  for each row
  execute function public.handle_file_editor_state_update();

drop trigger if exists on_file_editor_version_updated_timestamp on public.file_editor_versions;
create trigger on_file_editor_version_updated_timestamp
  before update on public.file_editor_versions
  for each row
  execute function public.handle_file_editor_version_update_timestamp();

drop trigger if exists on_file_ingestion_updated_timestamp on public.file_ingestions;
create trigger on_file_ingestion_updated_timestamp
  before update on public.file_ingestions
  for each row
  execute function public.handle_file_ingestion_update_timestamp();

-- Enable Row Level Security
alter table public.user_files enable row level security;
alter table public.file_editor_states enable row level security;
alter table public.file_editor_versions enable row level security;
alter table public.file_ingestions enable row level security;


-- Drop existing policies if they exist (for idempotency)
drop policy if exists "Users can view own files, service_role views all" on public.user_files;
drop policy if exists "Users can insert own files, service_role inserts all" on public.user_files;
drop policy if exists "Users can update own files, service_role updates all" on public.user_files;
drop policy if exists "Users can delete own files, service_role deletes all" on public.user_files;
drop policy if exists "Users can view own editor states, service_role views all" on public.file_editor_states;
drop policy if exists "Users can insert own editor states, service_role inserts all" on public.file_editor_states;
drop policy if exists "Users can update own editor states, service_role updates all" on public.file_editor_states;
drop policy if exists "Users can delete own editor states, service_role deletes all" on public.file_editor_states;
drop policy if exists "Users can view own editor versions, service_role views all" on public.file_editor_versions;
drop policy if exists "Users can insert own editor versions, service_role inserts all" on public.file_editor_versions;
drop policy if exists "Users can update own editor versions, service_role updates all" on public.file_editor_versions;
drop policy if exists "Users can delete own editor versions, service_role deletes all" on public.file_editor_versions;
drop policy if exists "Users can view own file ingestions, service_role views all" on public.file_ingestions;
drop policy if exists "Users can insert own file ingestions, service_role inserts all" on public.file_ingestions;
drop policy if exists "Users can update own file ingestions, service_role updates all" on public.file_ingestions;
drop policy if exists "Users can delete own file ingestions, service_role deletes all" on public.file_ingestions;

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

create policy "Users can view own editor states, service_role views all"
  on public.file_editor_states for select
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can insert own editor states, service_role inserts all"
  on public.file_editor_states for insert
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can update own editor states, service_role updates all"
  on public.file_editor_states for update
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can delete own editor states, service_role deletes all"
  on public.file_editor_states for delete
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can view own editor versions, service_role views all"
  on public.file_editor_versions for select
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can insert own editor versions, service_role inserts all"
  on public.file_editor_versions for insert
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can update own editor versions, service_role updates all"
  on public.file_editor_versions for update
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can delete own editor versions, service_role deletes all"
  on public.file_editor_versions for delete
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can view own file ingestions, service_role views all"
  on public.file_ingestions for select
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can insert own file ingestions, service_role inserts all"
  on public.file_ingestions for insert
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can update own file ingestions, service_role updates all"
  on public.file_ingestions for update
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can delete own file ingestions, service_role deletes all"
  on public.file_ingestions for delete
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- TEMPLATES SECTION
-- ============================================================================

-- User-managed reusable templates for documents, spreadsheets, and presentations.
-- The original uploaded file and generated template file both live in user_files;
-- this table stores the structured field/schema contract Meridian can use.
create table if not exists public.templates (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete cascade not null,
  name text not null,
  description text,
  kind text not null,
  status text not null default 'processing',
  source_file_id uuid references public.user_files(id) on delete set null,
  template_file_id uuid references public.user_files(id) on delete set null,
  source_ingestion_id uuid,
  source_hash text,
  template_schema jsonb not null default '{}'::jsonb,
  fields jsonb not null default '[]'::jsonb,
  preview_markdown text,
  metadata jsonb not null default '{}'::jsonb,
  error text,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null,

  constraint templates_name_length check (char_length(name) > 0 and char_length(name) <= 255),
  constraint templates_kind_check check (kind in ('document', 'spreadsheet', 'presentation')),
  constraint templates_status_check check (status in ('processing', 'completed', 'failed')),
  constraint templates_schema_object check (jsonb_typeof(template_schema) = 'object'),
  constraint templates_fields_array check (jsonb_typeof(fields) = 'array'),
  constraint templates_metadata_object check (jsonb_typeof(metadata) = 'object')
);

create index if not exists templates_user_updated_idx on public.templates(user_id, updated_at desc);
create index if not exists templates_user_kind_idx on public.templates(user_id, kind, updated_at desc);
create index if not exists templates_source_file_idx on public.templates(source_file_id);
create index if not exists templates_template_file_idx on public.templates(template_file_id);

create or replace function public.handle_template_update_timestamp()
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

drop trigger if exists on_template_updated_timestamp on public.templates;
create trigger on_template_updated_timestamp
  before update on public.templates
  for each row
  execute function public.handle_template_update_timestamp();

alter table public.templates enable row level security;

drop policy if exists "Users can view own templates, service_role views all" on public.templates;
drop policy if exists "Users can insert own templates, service_role inserts all" on public.templates;
drop policy if exists "Users can update own templates, service_role updates all" on public.templates;
drop policy if exists "Users can delete own templates, service_role deletes all" on public.templates;

create policy "Users can view own templates, service_role views all"
  on public.templates for select
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can insert own templates, service_role inserts all"
  on public.templates for insert
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can update own templates, service_role updates all"
  on public.templates for update
  using (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  with check (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

create policy "Users can delete own templates, service_role deletes all"
  on public.templates for delete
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

create or replace function public.handle_file_editor_version_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  version_file_path text;
begin
  if old.storage_path is not null then
    version_file_path := public.extract_file_path(old.storage_path);
    if version_file_path is not null and version_file_path != '' then
      delete from storage.objects
      where bucket_id = 'user-files'
        and name = version_file_path;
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

drop trigger if exists on_file_editor_version_deleted on public.file_editor_versions;
create trigger on_file_editor_version_deleted
  before delete on public.file_editor_versions
  for each row
  execute function public.handle_file_editor_version_delete();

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
