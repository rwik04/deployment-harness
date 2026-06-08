-- ============================================================================
-- public.projects — user-facing project (a folder that groups chats).
--
-- Distinct from public.workspace_projects, which stays as the agent/Meridian
-- artifact container (untouched). A `projects` row is created only by the
-- explicit "New project" action; chats link to it via their `project_id`
-- column. Phase A of the Projects & Chats refactor. Additive; idempotent.
-- ============================================================================
BEGIN;
SET LOCAL lock_timeout = '3s';

create table if not exists public.projects (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  status text not null default 'active' check (status in ('active', 'archived')),
  description text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_opened_at timestamptz
);

create index if not exists projects_user_status_idx
  on public.projects (user_id, status);
create index if not exists projects_user_updated_idx
  on public.projects (user_id, updated_at desc);

-- keep updated_at fresh on update
create or replace function public.handle_projects_update()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists on_projects_updated on public.projects;
create trigger on_projects_updated
  before update on public.projects
  for each row
  execute function public.handle_projects_update();

-- RLS: owner-or-service_role (mirrors workspace_projects)
alter table public.projects enable row level security;
drop policy if exists "projects_user_all" on public.projects;
create policy "projects_user_all" on public.projects
  for all
  using ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role')
  with check ((select public.get_user_id()) = user_id or (select public.get_user_role()) = 'service_role');

COMMIT;
