-- ============================================================================
-- MERIDIAN AUTO-SCHEDULE — scheduled tasks + run history
-- Target: Supabase / PostgreSQL
-- Depends: 01-profiles.sql  (public.get_user_id, public.get_user_role)
--          13-meridian.sql  (public.meridian_touch_updated_at trigger fn)
-- Runs after 13 (filename order), so that trigger fn + pgcrypto already exist.
--
-- User-defined recurring / one-time scheduled tasks that feed the Meridian
-- Task Bar. The agents-backend poller claims due tasks (claim_due_meridian_tasks)
-- and fires each by creating a fresh Meridian thread from the saved prompt.
-- Safe to run from scratch; idempotent.
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================================
-- 1. SCHEDULED TASKS
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.meridian_scheduled_tasks (
  task_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  project_id uuid,
  title text NOT NULL,
  prompt text NOT NULL,
  recurrence_type text NOT NULL DEFAULT 'once',
  recurrence jsonb NOT NULL DEFAULT '{}'::jsonb,
  cron_expression text,
  run_at timestamptz,
  timezone text NOT NULL DEFAULT 'UTC',
  start_at timestamptz,
  end_condition text NOT NULL DEFAULT 'never',
  end_runs integer,
  end_at timestamptz,
  status text NOT NULL DEFAULT 'active',
  run_count integer NOT NULL DEFAULT 0,
  last_run_at timestamptz,
  next_run_at timestamptz,
  llm_provider text,
  llm_model text,
  -- sensitive: Supabase refresh token for autonomous fire-time delegated auth.
  -- Supabase rotates it on each refresh, so the poller persists the rotated value.
  refresh_token text,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  claimed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT meridian_scheduled_tasks_title_length
    CHECK (char_length(title) > 0 AND char_length(title) <= 500),
  CONSTRAINT meridian_scheduled_tasks_prompt_length
    CHECK (char_length(prompt) > 0 AND char_length(prompt) <= 20000),
  CONSTRAINT meridian_scheduled_tasks_recurrence_type
    CHECK (recurrence_type IN ('once','daily','weekdays','weekly','monthly','custom')),
  CONSTRAINT meridian_scheduled_tasks_end_condition
    CHECK (end_condition IN ('never','after_n_runs','until_date')),
  CONSTRAINT meridian_scheduled_tasks_status
    CHECK (status IN ('active','paused','completed','failed')),
  CONSTRAINT meridian_scheduled_tasks_end_runs_positive
    CHECK (end_runs IS NULL OR end_runs > 0),
  CONSTRAINT meridian_scheduled_tasks_recurrence_object
    CHECK (jsonb_typeof(recurrence) = 'object'),
  CONSTRAINT meridian_scheduled_tasks_metadata_object
    CHECK (jsonb_typeof(metadata) = 'object')
);

CREATE INDEX IF NOT EXISTS idx_meridian_sched_user_status
  ON public.meridian_scheduled_tasks (user_id, status);

CREATE INDEX IF NOT EXISTS idx_meridian_sched_due
  ON public.meridian_scheduled_tasks (next_run_at)
  WHERE status = 'active';

-- ============================================================================
-- 2. TASK RUNS (per-fire execution history)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.meridian_task_runs (
  run_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  task_id uuid NOT NULL REFERENCES public.meridian_scheduled_tasks (task_id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'running',
  scheduled_for timestamptz NOT NULL,
  started_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz,
  thread_id uuid,
  error text,
  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT meridian_task_runs_status
    CHECK (status IN ('running','success','failed','skipped'))
);

CREATE INDEX IF NOT EXISTS idx_meridian_task_runs_task
  ON public.meridian_task_runs (task_id, started_at DESC);

-- updated_at trigger (reuses public.meridian_touch_updated_at from 13-meridian.sql)
DROP TRIGGER IF EXISTS meridian_scheduled_tasks_updated_at ON public.meridian_scheduled_tasks;
CREATE TRIGGER meridian_scheduled_tasks_updated_at
  BEFORE UPDATE ON public.meridian_scheduled_tasks
  FOR EACH ROW
  EXECUTE FUNCTION public.meridian_touch_updated_at();

-- ============================================================================
-- ROW LEVEL SECURITY (owner + service_role, matches 13-meridian.sql)
-- ============================================================================

ALTER TABLE public.meridian_scheduled_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meridian_task_runs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Meridian scheduled tasks select policy" ON public.meridian_scheduled_tasks;
CREATE POLICY "Meridian scheduled tasks select policy"
  ON public.meridian_scheduled_tasks FOR SELECT
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Meridian scheduled tasks insert policy" ON public.meridian_scheduled_tasks;
CREATE POLICY "Meridian scheduled tasks insert policy"
  ON public.meridian_scheduled_tasks FOR INSERT
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Meridian scheduled tasks update policy" ON public.meridian_scheduled_tasks;
CREATE POLICY "Meridian scheduled tasks update policy"
  ON public.meridian_scheduled_tasks FOR UPDATE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Meridian scheduled tasks delete policy" ON public.meridian_scheduled_tasks;
CREATE POLICY "Meridian scheduled tasks delete policy"
  ON public.meridian_scheduled_tasks FOR DELETE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Meridian task runs select policy" ON public.meridian_task_runs;
CREATE POLICY "Meridian task runs select policy"
  ON public.meridian_task_runs FOR SELECT
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Meridian task runs insert policy" ON public.meridian_task_runs;
CREATE POLICY "Meridian task runs insert policy"
  ON public.meridian_task_runs FOR INSERT
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Meridian task runs update policy" ON public.meridian_task_runs;
CREATE POLICY "Meridian task runs update policy"
  ON public.meridian_task_runs FOR UPDATE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Meridian task runs delete policy" ON public.meridian_task_runs;
CREATE POLICY "Meridian task runs delete policy"
  ON public.meridian_task_runs FOR DELETE
  USING (
    (SELECT public.get_user_id()) = user_id
    OR (SELECT public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- ATOMIC DUE-CLAIM (used by the agents-backend poller)
-- FOR UPDATE SKIP LOCKED makes it safe across replicas; the 5-minute reclaim
-- window recovers tasks abandoned by a crashed pod. Service-role (BYPASSRLS)
-- is the only intended caller.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.claim_due_meridian_tasks(p_now timestamptz, p_limit integer)
RETURNS SETOF public.meridian_scheduled_tasks
LANGUAGE plpgsql
AS $$
BEGIN
  RETURN QUERY
  UPDATE public.meridian_scheduled_tasks t
  SET claimed_at = p_now
  WHERE t.task_id IN (
    SELECT task_id
    FROM public.meridian_scheduled_tasks
    WHERE status = 'active'
      AND next_run_at IS NOT NULL
      AND next_run_at <= p_now
      AND (claimed_at IS NULL OR claimed_at < p_now - interval '5 minutes')
    ORDER BY next_run_at
    LIMIT GREATEST(p_limit, 0)
    FOR UPDATE SKIP LOCKED
  )
  RETURNING t.*;
END;
$$;

COMMIT;
