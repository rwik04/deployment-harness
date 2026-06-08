-- ============================================================================
-- FORECASTOR AGENT – PRODUCTION DATABASE SCHEMA
-- Supabase / PostgreSQL
-- ============================================================================
-- Purpose:
--   Persistent storage for NLP-driven FP&A Forecasting Agent with:
--   - Long-lived chats (sidebar items)
--   - LangGraph conversations (thread_id)
--   - Deterministic step-by-step execution logs
--   - Forecast-specific result storage (KPIs, anomalies, charts)
-- ============================================================================

BEGIN;

-- ============================================================================
-- 0. EXTENSIONS
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================================
-- 1. CHATS
-- Long-lived user workspaces (sidebar items)
-- ============================================================================

CREATE TABLE IF NOT EXISTS forecastor_chats (
  chat_id     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title       text NOT NULL,
  metadata    jsonb DEFAULT '{}'::jsonb,
  created_at  timestamptz DEFAULT now(),
  updated_at  timestamptz DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_forecastor_chats_user
  ON forecastor_chats(user_id);

CREATE INDEX IF NOT EXISTS idx_forecastor_chats_updated
  ON forecastor_chats(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_forecastor_chats_title_fts
  ON forecastor_chats
  USING gin (to_tsvector('english', title));

CREATE INDEX IF NOT EXISTS idx_forecastor_chats_user_updated
  ON forecastor_chats(user_id, updated_at DESC);

-- ============================================================================
-- 2. CONVERSATIONS
-- 1 LangGraph thread_id = 1 forecast execution
-- ============================================================================

CREATE TABLE IF NOT EXISTS forecastor_conversations (
  conversation_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id         uuid NOT NULL REFERENCES forecastor_chats(chat_id) ON DELETE CASCADE,
  user_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  thread_id       text NOT NULL UNIQUE,

  title           text,
  query           text NOT NULL,

  -- Forecast-specific fields
  task_type       text DEFAULT 'forecast',
  kpis            text[],
  forecast_horizon int,
  model_used      text,

  -- CSV sources (references to user_files)
  csv_file_ids    jsonb DEFAULT '[]'::jsonb,

  -- Results
  executive_summary text,
  analysis        text,
  recommendations jsonb,
  chart_data      jsonb,
  results_json    jsonb,

  status          text DEFAULT 'running',
  created_at      timestamptz DEFAULT now(),
  finished_at     timestamptz,

  CONSTRAINT forecastor_task_type_check
    CHECK (task_type IN ('forecast', 'anomaly', 'both'))
);

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_chat
  ON forecastor_conversations(chat_id);

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_user
  ON forecastor_conversations(user_id);

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_thread
  ON forecastor_conversations(thread_id);

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_created
  ON forecastor_conversations(created_at DESC);

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_query_fts
  ON forecastor_conversations
  USING gin (to_tsvector('english', query));

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_chat_status
  ON forecastor_conversations(chat_id, status);

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_chat_created
  ON forecastor_conversations(chat_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_forecastor_conversations_running
  ON forecastor_conversations(chat_id, created_at DESC)
  WHERE status = 'running';

-- ============================================================================
-- 3. CONVERSATION STEPS
-- Deterministic, append-only execution log
-- ============================================================================

CREATE TABLE IF NOT EXISTS forecastor_conversation_steps (
  step_id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES forecastor_conversations(conversation_id) ON DELETE CASCADE,
  user_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  step_index      int NOT NULL,

  node_type       text NOT NULL,
  actor           text,

  input_json      jsonb DEFAULT '{}'::jsonb,
  output_json     jsonb,

  -- Forecast-specific step fields
  csv_source_url  text,
  forecaster_job_id text,
  forecaster_status text,
  results_parquet_path text,
  metrics_json    jsonb,

  execution_status text DEFAULT 'pending',
  started_at      timestamptz,
  finished_at     timestamptz,
  duration_ms     int,

  error_details   jsonb,

  CONSTRAINT uniq_forecastor_step
    UNIQUE (conversation_id, step_index),

  CONSTRAINT forecastor_execution_status_check
    CHECK (execution_status IN ('pending','running','ok','failed','skipped'))
);

CREATE INDEX IF NOT EXISTS idx_forecastor_steps_latest
  ON forecastor_conversation_steps (conversation_id, step_index DESC);

CREATE INDEX IF NOT EXISTS idx_forecastor_steps_user
  ON forecastor_conversation_steps (user_id);

CREATE INDEX IF NOT EXISTS idx_forecastor_steps_node
  ON forecastor_conversation_steps (conversation_id, node_type);

CREATE INDEX IF NOT EXISTS idx_forecastor_steps_failed
  ON forecastor_conversation_steps (execution_status)
  WHERE execution_status != 'ok';

-- ============================================================================
-- 4. CONVERSATION CSV SOURCES (junction table)
-- Links conversations to user-uploaded CSV files (mirrors dash_dashboard_csv_sources)
-- ============================================================================

CREATE TABLE IF NOT EXISTS forecastor_conversation_csv_sources (
  conversation_id uuid NOT NULL REFERENCES forecastor_conversations(conversation_id) ON DELETE CASCADE,
  file_id         uuid NOT NULL REFERENCES public.user_files(id) ON DELETE CASCADE,
  display_name    text NOT NULL,
  is_primary      boolean DEFAULT false NOT NULL,
  added_at        timestamptz DEFAULT now() NOT NULL,

  PRIMARY KEY (conversation_id, file_id),

  CONSTRAINT forecastor_csv_display_name_not_empty CHECK (char_length(display_name) > 0)
);

CREATE INDEX IF NOT EXISTS idx_forecastor_csv_sources_conversation
  ON forecastor_conversation_csv_sources(conversation_id);

CREATE INDEX IF NOT EXISTS idx_forecastor_csv_sources_file
  ON forecastor_conversation_csv_sources(file_id);

CREATE INDEX IF NOT EXISTS idx_forecastor_csv_sources_primary
  ON forecastor_conversation_csv_sources(conversation_id, is_primary)
  WHERE is_primary = true;

-- ============================================================================
-- 5. ROW LEVEL SECURITY (SUPABASE)
-- ============================================================================

ALTER TABLE forecastor_chats ENABLE ROW LEVEL SECURITY;
ALTER TABLE forecastor_conversations ENABLE ROW LEVEL SECURITY;
ALTER TABLE forecastor_conversation_steps ENABLE ROW LEVEL SECURITY;
ALTER TABLE forecastor_conversation_csv_sources ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- CHATS RLS Policies
-- ============================================================================

DROP POLICY IF EXISTS "Forecastor chats select policy" ON forecastor_chats;
CREATE POLICY "Forecastor chats select policy"
  ON forecastor_chats FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor chats insert policy" ON forecastor_chats;
CREATE POLICY "Forecastor chats insert policy"
  ON forecastor_chats FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor chats update policy" ON forecastor_chats;
CREATE POLICY "Forecastor chats update policy"
  ON forecastor_chats FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor chats delete policy" ON forecastor_chats;
CREATE POLICY "Forecastor chats delete policy"
  ON forecastor_chats FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- CONVERSATIONS RLS Policies
-- ============================================================================

DROP POLICY IF EXISTS "Forecastor conversations select policy" ON forecastor_conversations;
CREATE POLICY "Forecastor conversations select policy"
  ON forecastor_conversations FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor conversations insert policy" ON forecastor_conversations;
CREATE POLICY "Forecastor conversations insert policy"
  ON forecastor_conversations FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor conversations update policy" ON forecastor_conversations;
CREATE POLICY "Forecastor conversations update policy"
  ON forecastor_conversations FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor conversations delete policy" ON forecastor_conversations;
CREATE POLICY "Forecastor conversations delete policy"
  ON forecastor_conversations FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- CONVERSATION STEPS RLS Policies
-- ============================================================================

DROP POLICY IF EXISTS "Forecastor steps select policy" ON forecastor_conversation_steps;
CREATE POLICY "Forecastor steps select policy"
  ON forecastor_conversation_steps FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor steps insert policy" ON forecastor_conversation_steps;
CREATE POLICY "Forecastor steps insert policy"
  ON forecastor_conversation_steps FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor steps update policy" ON forecastor_conversation_steps;
CREATE POLICY "Forecastor steps update policy"
  ON forecastor_conversation_steps FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Forecastor steps delete policy" ON forecastor_conversation_steps;
CREATE POLICY "Forecastor steps delete policy"
  ON forecastor_conversation_steps FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- CSV SOURCES RLS Policies
-- ============================================================================

DROP POLICY IF EXISTS "Forecastor csv sources select policy" ON forecastor_conversation_csv_sources;
CREATE POLICY "Forecastor csv sources select policy"
  ON forecastor_conversation_csv_sources FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM forecastor_conversations fc
      WHERE fc.conversation_id = forecastor_conversation_csv_sources.conversation_id
        AND (
          fc.user_id = (select public.get_user_id())
          OR (select public.get_user_role()) = 'service_role'
        )
    )
  );

DROP POLICY IF EXISTS "Forecastor csv sources insert policy" ON forecastor_conversation_csv_sources;
CREATE POLICY "Forecastor csv sources insert policy"
  ON forecastor_conversation_csv_sources FOR INSERT
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM forecastor_conversations fc
      WHERE fc.conversation_id = forecastor_conversation_csv_sources.conversation_id
        AND (
          fc.user_id = (select public.get_user_id())
          OR (select public.get_user_role()) = 'service_role'
        )
    )
  );

DROP POLICY IF EXISTS "Forecastor csv sources delete policy" ON forecastor_conversation_csv_sources;
CREATE POLICY "Forecastor csv sources delete policy"
  ON forecastor_conversation_csv_sources FOR DELETE
  USING (
    EXISTS (
      SELECT 1 FROM forecastor_conversations fc
      WHERE fc.conversation_id = forecastor_conversation_csv_sources.conversation_id
        AND (
          fc.user_id = (select public.get_user_id())
          OR (select public.get_user_role()) = 'service_role'
        )
    )
  );

-- ============================================================================
-- 6. TRIGGERS
-- ============================================================================

-- Trigger: auto-update chat.updated_at
CREATE OR REPLACE FUNCTION update_forecastor_chat_timestamp()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS forecastor_chats_updated_at ON forecastor_chats;

CREATE TRIGGER forecastor_chats_updated_at
BEFORE UPDATE ON forecastor_chats
FOR EACH ROW
EXECUTE FUNCTION update_forecastor_chat_timestamp();

-- Trigger: sync user_id from chat to conversation (denormalization)
CREATE OR REPLACE FUNCTION sync_forecastor_conversation_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM forecastor_chats
    WHERE chat_id = NEW.chat_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_forecastor_conversation_user_id_trigger ON forecastor_conversations;

CREATE TRIGGER sync_forecastor_conversation_user_id_trigger
BEFORE INSERT OR UPDATE OF chat_id ON forecastor_conversations
FOR EACH ROW
EXECUTE FUNCTION sync_forecastor_conversation_user_id();

-- Trigger: sync user_id from conversation to step (denormalization)
CREATE OR REPLACE FUNCTION sync_forecastor_step_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM forecastor_conversations
    WHERE conversation_id = NEW.conversation_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_forecastor_step_user_id_trigger ON forecastor_conversation_steps;

CREATE TRIGGER sync_forecastor_step_user_id_trigger
BEFORE INSERT OR UPDATE OF conversation_id ON forecastor_conversation_steps
FOR EACH ROW
EXECUTE FUNCTION sync_forecastor_step_user_id();

COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN;
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.forecastor_chats ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_forecastor_chats_workspace_project_id
  ON public.forecastor_chats (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.forecastor_chats ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_forecastor_chats_project_id
  ON public.forecastor_chats (project_id);
COMMIT;
