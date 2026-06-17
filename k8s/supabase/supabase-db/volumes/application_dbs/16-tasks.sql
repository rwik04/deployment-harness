-- ============================================================================
-- TASKS — standalone scheduled tasks + run history
-- Target: Supabase / PostgreSQL
-- Depends: 01-profiles.sql  (public.get_user_id, public.get_user_role)
--          13-meridian.sql  (public.meridian_touch_updated_at trigger fn)
-- Runs after 13 (filename order), so the trigger fn + pgcrypto already exist.
--
-- Powers the dedicated Tasks page (left nav). A task captures instructions,
-- what it runs against (Meridian orchestration or a single agent, plus
-- agents/tools/database in run_config), a recurrence with start time + goal
-- time (auto-stop), and an end condition. Execution (the firing poller) is a
-- later pass; lifecycle columns (status/next_run_at/run_count/claimed_at) are
-- provisioned for it now.
--
-- Supersedes the abandoned Meridian-coupled "Auto-Schedule" schema
-- (16-meridian-schedules.sql), whose tables were never used — they are dropped
-- below. Safe to run from scratch; idempotent.
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ----------------------------------------------------------------------------
-- 0. Drop the abandoned Meridian Auto-Schedule objects (unused in production).
-- ----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.claim_due_meridian_tasks(timestamptz, integer);
DROP TABLE IF EXISTS public.meridian_task_runs CASCADE;
DROP TABLE IF EXISTS public.meridian_scheduled_tasks CASCADE;

-- ============================================================================
-- 1. SCHEDULED TASKS
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.scheduled_tasks (
  task_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  project_id uuid,
  title text NOT NULL,
  instructions text NOT NULL,
  -- What the task runs against.
  target_type text NOT NULL DEFAULT 'meridian',
  target_agent_id text,
  run_config jsonb NOT NULL DEFAULT '{}'::jsonb,
  -- Schedule.
  recurrence_type text NOT NULL DEFAULT 'once',
  recurrence jsonb NOT NULL DEFAULT '{}'::jsonb,
  cron_expression text,
  run_at timestamptz,
  timezone text NOT NULL DEFAULT 'UTC',
  start_at timestamptz,
  -- Goal time: max run duration in seconds; auto-stop honors it at execution.
  goal_seconds integer,
  -- End condition.
  end_condition text NOT NULL DEFAULT 'never',
  end_runs integer,
  end_at timestamptz,
  -- Lifecycle (firing poller, later pass).
  status text NOT NULL DEFAULT 'active',
  run_count integer NOT NULL DEFAULT 0,
  last_run_at timestamptz,
  next_run_at timestamptz,
  claimed_at timestamptz,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT scheduled_tasks_title_length
    CHECK (char_length(title) > 0 AND char_length(title) <= 500),
  CONSTRAINT scheduled_tasks_instructions_length
    CHECK (char_length(instructions) > 0 AND char_length(instructions) <= 20000),
  CONSTRAINT scheduled_tasks_target_type
    CHECK (target_type IN ('meridian','agent')),
  CONSTRAINT scheduled_tasks_target_agent_required
    CHECK (target_type <> 'agent' OR (target_agent_id IS NOT NULL AND char_length(target_agent_id) > 0)),
  CONSTRAINT scheduled_tasks_recurrence_type
    CHECK (recurrence_type IN ('once','daily','weekdays','weekly','monthly','custom')),
  CONSTRAINT scheduled_tasks_end_condition
    CHECK (end_condition IN ('never','after_n_runs','until_date')),
  CONSTRAINT scheduled_tasks_status
    CHECK (status IN ('active','paused','completed','failed')),
  CONSTRAINT scheduled_tasks_end_runs_positive
    CHECK (end_runs IS NULL OR end_runs > 0),
  CONSTRAINT scheduled_tasks_goal_seconds_positive
    CHECK (goal_seconds IS NULL OR goal_seconds > 0),
  CONSTRAINT scheduled_tasks_run_config_object
    CHECK (jsonb_typeof(run_config) = 'object'),
  CONSTRAINT scheduled_tasks_recurrence_object
    CHECK (jsonb_typeof(recurrence) = 'object'),
  CONSTRAINT scheduled_tasks_metadata_object
    CHECK (jsonb_typeof(metadata) = 'object')
);

CREATE INDEX IF NOT EXISTS idx_scheduled_tasks_user_status
  ON public.scheduled_tasks (user_id, status);

CREATE INDEX IF NOT EXISTS idx_scheduled_tasks_due
  ON public.scheduled_tasks (next_run_at)
  WHERE status = 'active';

-- ============================================================================
-- 2. TASK RUNS (per-fire execution history)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.scheduled_task_runs (
  run_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  task_id uuid NOT NULL REFERENCES public.scheduled_tasks (task_id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'running',
  scheduled_for timestamptz,
  started_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz,
  -- A fired run produces either a Meridian thread or a single-agent conversation.
  thread_id uuid,
  conversation_id uuid,
  error text,
  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT scheduled_task_runs_status
    CHECK (status IN ('running','success','failed','skipped','stopped'))
);

CREATE INDEX IF NOT EXISTS idx_scheduled_task_runs_task
  ON public.scheduled_task_runs (task_id, started_at DESC);

-- updated_at trigger (reuses public.meridian_touch_updated_at from 13-meridian.sql)
DROP TRIGGER IF EXISTS scheduled_tasks_updated_at ON public.scheduled_tasks;
CREATE TRIGGER scheduled_tasks_updated_at
  BEFORE UPDATE ON public.scheduled_tasks
  FOR EACH ROW
  EXECUTE FUNCTION public.meridian_touch_updated_at();

-- ============================================================================
-- ROW LEVEL SECURITY (owner + service_role, matches 13-meridian.sql)
-- ============================================================================

ALTER TABLE public.scheduled_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.scheduled_task_runs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Scheduled tasks select policy" ON public.scheduled_tasks;
CREATE POLICY "Scheduled tasks select policy"
  ON public.scheduled_tasks FOR SELECT
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Scheduled tasks insert policy" ON public.scheduled_tasks;
CREATE POLICY "Scheduled tasks insert policy"
  ON public.scheduled_tasks FOR INSERT
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Scheduled tasks update policy" ON public.scheduled_tasks;
CREATE POLICY "Scheduled tasks update policy"
  ON public.scheduled_tasks FOR UPDATE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Scheduled tasks delete policy" ON public.scheduled_tasks;
CREATE POLICY "Scheduled tasks delete policy"
  ON public.scheduled_tasks FOR DELETE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Scheduled task runs select policy" ON public.scheduled_task_runs;
CREATE POLICY "Scheduled task runs select policy"
  ON public.scheduled_task_runs FOR SELECT
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Scheduled task runs insert policy" ON public.scheduled_task_runs;
CREATE POLICY "Scheduled task runs insert policy"
  ON public.scheduled_task_runs FOR INSERT
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Scheduled task runs update policy" ON public.scheduled_task_runs;
CREATE POLICY "Scheduled task runs update policy"
  ON public.scheduled_task_runs FOR UPDATE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Scheduled task runs delete policy" ON public.scheduled_task_runs;
CREATE POLICY "Scheduled task runs delete policy"
  ON public.scheduled_task_runs FOR DELETE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

COMMIT;
