-- Set user context for this script
\set pguser `echo "$POSTGRES_USER"`
SET ROLE :pguser;

-- ============================================================================
-- TOKEN USAGE SECTION (Token Counter & Usage Indicator)
--
-- Append-only usage ledger + per-session cumulative totals + per-user/day budget
-- counter. Budget config columns live on public.profiles (01-profiles.sql).
-- Mirrors agents_deployment/supabase/migrations/2026-06-22_token_counter.sql.
-- ============================================================================

create table if not exists public.token_usage_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  session_id text not null,
  chat_id text,
  activity_id text,
  model text,
  provider text,
  surface text,
  input_tokens integer not null default 0,
  output_tokens integer not null default 0,
  total_tokens integer not null default 0,
  cache_read_tokens integer not null default 0,
  cache_write_tokens integer not null default 0,
  reasoning_tokens integer not null default 0,
  request_id text,
  day_key date not null,
  created_at timestamptz not null default now()
);

create unique index if not exists token_usage_events_dedup_idx
  on public.token_usage_events (session_id, request_id)
  where request_id is not null;
create index if not exists token_usage_events_user_day_idx
  on public.token_usage_events (user_id, day_key);
create index if not exists token_usage_events_session_idx
  on public.token_usage_events (session_id);

create table if not exists public.token_usage_sessions (
  session_id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  chat_id text,
  input_tokens bigint not null default 0,
  output_tokens bigint not null default 0,
  total_tokens bigint not null default 0,
  cache_read_tokens bigint not null default 0,
  cache_write_tokens bigint not null default 0,
  reasoning_tokens bigint not null default 0,
  last_input_tokens integer not null default 0,
  model text,
  updated_at timestamptz not null default now()
);
create index if not exists token_usage_sessions_user_idx
  on public.token_usage_sessions (user_id);

create table if not exists public.token_usage_daily (
  user_id uuid not null references auth.users(id) on delete cascade,
  day_key date not null,
  total_tokens bigint not null default 0,
  updated_at timestamptz not null default now(),
  primary key (user_id, day_key)
);

-- per-chat columns + indexes (existing DBs: create-if-not-exists above won't
-- alter an existing table, so add explicitly)
alter table public.token_usage_events   add column if not exists chat_id text;
alter table public.token_usage_sessions add column if not exists chat_id text;
create index if not exists token_usage_sessions_user_chat_idx
  on public.token_usage_sessions (user_id, chat_id);
create index if not exists token_usage_events_chat_idx
  on public.token_usage_events (chat_id);

-- per-activity column + index
alter table public.token_usage_events add column if not exists activity_id text;
create index if not exists token_usage_events_chat_activity_idx
  on public.token_usage_events (chat_id, activity_id);

-- replace the RPC: drop prior signatures (13-arg, 14-arg) before recreating so
-- no stale overload remains → PostgREST named-param ambiguity
drop function if exists public.record_token_usage(
  uuid, text, text, text, text, integer, integer, integer, integer, integer, integer, text, date
);
drop function if exists public.record_token_usage(
  uuid, text, text, text, text, integer, integer, integer, integer, integer, integer, text, date, text
);

create or replace function public.record_token_usage(
  p_user_id uuid,
  p_session_id text,
  p_model text,
  p_provider text,
  p_surface text,
  p_input integer,
  p_output integer,
  p_total integer,
  p_cache_read integer,
  p_cache_write integer,
  p_reasoning integer,
  p_request_id text,
  p_day_key date,
  p_chat_id text default null,
  p_activity_id text default null
) returns public.token_usage_sessions
language plpgsql
security definer
set search_path = public
as $$
declare
  v_rowcount integer;
  v_session public.token_usage_sessions;
begin
  if p_request_id is null then
    insert into public.token_usage_events(
      user_id, session_id, chat_id, activity_id, model, provider, surface,
      input_tokens, output_tokens, total_tokens,
      cache_read_tokens, cache_write_tokens, reasoning_tokens,
      request_id, day_key)
    values (p_user_id, p_session_id, p_chat_id, p_activity_id, p_model, p_provider, p_surface,
      p_input, p_output, p_total, p_cache_read, p_cache_write, p_reasoning,
      null, p_day_key);
    v_rowcount := 1;
  else
    insert into public.token_usage_events(
      user_id, session_id, chat_id, activity_id, model, provider, surface,
      input_tokens, output_tokens, total_tokens,
      cache_read_tokens, cache_write_tokens, reasoning_tokens,
      request_id, day_key)
    values (p_user_id, p_session_id, p_chat_id, p_activity_id, p_model, p_provider, p_surface,
      p_input, p_output, p_total, p_cache_read, p_cache_write, p_reasoning,
      p_request_id, p_day_key)
    on conflict (session_id, request_id) where request_id is not null do nothing;
    get diagnostics v_rowcount = row_count;
  end if;

  if v_rowcount = 0 then
    select * into v_session from public.token_usage_sessions where session_id = p_session_id;
    if found then
      return v_session;
    end if;
  end if;

  insert into public.token_usage_sessions(
    session_id, user_id, chat_id, input_tokens, output_tokens, total_tokens,
    cache_read_tokens, cache_write_tokens, reasoning_tokens, last_input_tokens, model, updated_at)
  values (p_session_id, p_user_id, p_chat_id, p_input, p_output, p_total,
    p_cache_read, p_cache_write, p_reasoning, p_input, p_model, now())
  on conflict (session_id) do update set
    chat_id           = coalesce(excluded.chat_id, public.token_usage_sessions.chat_id),
    input_tokens      = public.token_usage_sessions.input_tokens + excluded.input_tokens,
    output_tokens     = public.token_usage_sessions.output_tokens + excluded.output_tokens,
    total_tokens      = public.token_usage_sessions.total_tokens + excluded.total_tokens,
    cache_read_tokens = public.token_usage_sessions.cache_read_tokens + excluded.cache_read_tokens,
    cache_write_tokens= public.token_usage_sessions.cache_write_tokens + excluded.cache_write_tokens,
    reasoning_tokens  = public.token_usage_sessions.reasoning_tokens + excluded.reasoning_tokens,
    last_input_tokens = case when excluded.last_input_tokens > 0
                             then excluded.last_input_tokens
                             else public.token_usage_sessions.last_input_tokens end,
    model             = coalesce(excluded.model, public.token_usage_sessions.model),
    updated_at        = now()
  returning * into v_session;

  insert into public.token_usage_daily(user_id, day_key, total_tokens, updated_at)
  values (p_user_id, p_day_key, p_total, now())
  on conflict (user_id, day_key) do update set
    total_tokens = public.token_usage_daily.total_tokens + excluded.total_tokens,
    updated_at   = now();

  return v_session;
end;
$$;

alter table public.token_usage_events   enable row level security;
alter table public.token_usage_sessions enable row level security;
alter table public.token_usage_daily    enable row level security;

drop policy if exists token_usage_events_select_own on public.token_usage_events;
create policy token_usage_events_select_own on public.token_usage_events
  for select using (user_id = public.get_user_id());

drop policy if exists token_usage_sessions_select_own on public.token_usage_sessions;
create policy token_usage_sessions_select_own on public.token_usage_sessions
  for select using (user_id = public.get_user_id());

drop policy if exists token_usage_daily_select_own on public.token_usage_daily;
create policy token_usage_daily_select_own on public.token_usage_daily
  for select using (user_id = public.get_user_id());

grant execute on function public.record_token_usage(
  uuid, text, text, text, text, integer, integer, integer, integer, integer, integer, text, date, text, text
) to authenticated, service_role;
