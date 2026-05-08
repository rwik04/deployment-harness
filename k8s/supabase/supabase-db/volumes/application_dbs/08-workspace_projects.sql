-- Set user context for this script
\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;

-- ============================================================================
-- WORKSPACE PROJECTS SECTION
-- ============================================================================

-- FinAIance autonomous workspace tables.
-- Depends on profiles.sql for helper functions and files.sql for public.user_files.

create extension if not exists pgcrypto;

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

create table if not exists public.workspace_projects (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  status text not null default 'active' check (status in ('active', 'archived', 'completed', 'running', 'failed')),
  summary text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_opened_at timestamptz
);

create table if not exists public.workspace_project_artifacts (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.workspace_projects(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  artifact_type text not null check (artifact_type in ('presentation', 'report', 'dashboard', 'document', 'spreadsheet', 'image', 'query_result', 'model_output', 'orchestration', 'file')),
  title text not null,
  status text not null default 'draft' check (status in ('draft', 'running', 'completed', 'failed', 'archived')),
  source_agent text,
  external_ref text,
  file_id uuid references public.user_files(id) on delete set null,
  preview jsonb not null default '{}'::jsonb,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.workspace_project_sources (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.workspace_projects(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  source_type text not null check (source_type in ('file', 'knowledge_doc', 'url', 'artifact')),
  title text not null,
  file_id uuid references public.user_files(id) on delete set null,
  knowledge_doc_id text,
  url text,
  artifact_id uuid references public.workspace_project_artifacts(id) on delete set null,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.workspace_project_events (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.workspace_projects(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  event_type text not null,
  status text not null default 'completed',
  source_agent text,
  artifact_id uuid references public.workspace_project_artifacts(id) on delete set null,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists workspace_projects_user_updated_idx on public.workspace_projects(user_id, updated_at desc);
create index if not exists workspace_artifacts_user_type_idx on public.workspace_project_artifacts(user_id, artifact_type, updated_at desc);
create index if not exists workspace_artifacts_project_idx on public.workspace_project_artifacts(project_id, updated_at desc);
create index if not exists workspace_sources_project_idx on public.workspace_project_sources(project_id, created_at desc);
create index if not exists workspace_events_project_idx on public.workspace_project_events(project_id, created_at desc);

create or replace function public.handle_workspace_project_update()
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

create or replace function public.handle_workspace_project_artifact_update()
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

drop trigger if exists on_workspace_project_updated on public.workspace_projects;
create trigger on_workspace_project_updated
  before update on public.workspace_projects
  for each row
  execute function public.handle_workspace_project_update();

drop trigger if exists on_workspace_project_artifact_updated on public.workspace_project_artifacts;
create trigger on_workspace_project_artifact_updated
  before update on public.workspace_project_artifacts
  for each row
  execute function public.handle_workspace_project_artifact_update();

alter table public.workspace_projects enable row level security;
alter table public.workspace_project_artifacts enable row level security;
alter table public.workspace_project_sources enable row level security;
alter table public.workspace_project_events enable row level security;

drop policy if exists "workspace_projects_user_all" on public.workspace_projects;
drop policy if exists "workspace_artifacts_user_all" on public.workspace_project_artifacts;
drop policy if exists "workspace_sources_user_all" on public.workspace_project_sources;
drop policy if exists "workspace_events_user_all" on public.workspace_project_events;

create policy "workspace_projects_user_all" on public.workspace_projects
  for all
  using ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role')
  with check ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role');

create policy "workspace_artifacts_user_all" on public.workspace_project_artifacts
  for all
  using ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role')
  with check ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role');

create policy "workspace_sources_user_all" on public.workspace_project_sources
  for all
  using ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role')
  with check ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role');

create policy "workspace_events_user_all" on public.workspace_project_events
  for all
  using ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role')
  with check ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role');
