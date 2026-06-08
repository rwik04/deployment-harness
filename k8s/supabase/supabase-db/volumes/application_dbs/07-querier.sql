-- ============================================================================
-- QUERIER AGENT – FINAL PRODUCTION DATABASE SCHEMA
-- Supabase / PostgreSQL
-- ============================================================================
-- Purpose:
--   Persistent storage for Text-to-SQL agent with:
--   - Long-lived chats
--   - LangGraph conversations (thread_id)
--   - Deterministic step-by-step execution logs
--   - Crash-safe checkpoints
--   - Evaluation & analytics support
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

CREATE TABLE querier_chats (
  chat_id     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title       text NOT NULL,
  metadata    jsonb DEFAULT '{}'::jsonb,
  created_at  timestamptz DEFAULT now(),
  updated_at  timestamptz DEFAULT now()
);

CREATE INDEX idx_querier_chats_user
  ON querier_chats(user_id);

CREATE INDEX idx_querier_chats_updated
  ON querier_chats(updated_at DESC);

CREATE INDEX idx_querier_chats_title_fts
  ON querier_chats
  USING gin (to_tsvector('english', title));

-- ============================================================================
-- 2. CONVERSATIONS
-- 1 LangGraph thread_id = 1 execution
-- ============================================================================

CREATE TABLE querier_conversations (
  conversation_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id         uuid NOT NULL REFERENCES querier_chats(chat_id) ON DELETE CASCADE,
  user_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  thread_id       text NOT NULL UNIQUE,

  title           text,
  query           text NOT NULL,
  instruction     text,
  db_source       jsonb,

  status          text DEFAULT 'running',
  created_at      timestamptz DEFAULT now(),
  finished_at     timestamptz,
  answer          jsonb,
  
  CONSTRAINT querier_conversation_status_check
    CHECK (status IN ('running', 'completed', 'failed'))
);

CREATE INDEX idx_querier_conversations_chat
  ON querier_conversations(chat_id);

CREATE INDEX idx_querier_conversations_user
  ON querier_conversations(user_id);

CREATE INDEX idx_querier_conversations_thread
  ON querier_conversations(thread_id);

CREATE INDEX idx_querier_conversations_created
  ON querier_conversations(created_at DESC);

CREATE INDEX idx_querier_conversations_query_fts
  ON querier_conversations
  USING gin (to_tsvector('english', query));

-- Composite indexes for common query patterns
CREATE INDEX idx_querier_conversations_chat_status
  ON querier_conversations(chat_id, status);

CREATE INDEX idx_querier_conversations_chat_created
  ON querier_conversations(chat_id, created_at DESC);

CREATE INDEX idx_querier_chats_user_updated
  ON querier_chats(user_id, updated_at DESC);

-- Partial index for active conversations
CREATE INDEX idx_querier_conversations_running
  ON querier_conversations(chat_id, created_at DESC)
  WHERE status = 'running';

-- ============================================================================
-- 3. CONVERSATION STEPS
-- Deterministic, append-only execution log
-- ============================================================================

CREATE TABLE querier_conversation_steps (
  step_id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES querier_conversations(conversation_id) ON DELETE CASCADE,
  user_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  step_index      int NOT NULL,

  node_type       text NOT NULL,
  actor           text,

  input_json      jsonb DEFAULT '{}'::jsonb,
  output_json     jsonb,
  output_s3_path  text,

  -- SQL-specific fields
  sql_text        text,
  sql_params      jsonb,
  row_count       bigint,
  rows_preview    jsonb,
  result_s3_path  text,

  execution_status text DEFAULT 'pending',
  started_at      timestamptz,
  finished_at     timestamptz,
  duration_ms     int,

  error_details   jsonb,
  provenance      jsonb,
  checkpoint_ptr  text,

  CONSTRAINT uniq_querier_step
    UNIQUE (conversation_id, step_index),

  CONSTRAINT execution_status_check
    CHECK (execution_status IN ('pending','running','ok','failed','skipped'))
);

CREATE INDEX idx_querier_steps_latest
  ON querier_conversation_steps (conversation_id, step_index DESC);

CREATE INDEX idx_querier_steps_user
  ON querier_conversation_steps (user_id);

CREATE INDEX idx_querier_steps_node
  ON querier_conversation_steps (conversation_id, node_type);

CREATE INDEX idx_querier_steps_failed
  ON querier_conversation_steps (execution_status)
  WHERE execution_status != 'ok';

-- ============================================================================
-- 4. LANGGRAPH CHECKPOINTS
-- Crash-safe resume and replay
-- ============================================================================

CREATE TABLE querier_checkpoints (
  checkpoint_id   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES querier_conversations(conversation_id) ON DELETE CASCADE,
  user_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  thread_id       text NOT NULL,
  step_index      int NOT NULL,
  state_json      jsonb,
  s3_path         text,
  created_at      timestamptz DEFAULT now(),
  notes           text
);

CREATE UNIQUE INDEX idx_querier_checkpoint_thread_step
  ON querier_checkpoints (thread_id, step_index);

CREATE INDEX idx_querier_checkpoint_latest
  ON querier_checkpoints (conversation_id, step_index DESC);

CREATE INDEX idx_querier_checkpoint_user
  ON querier_checkpoints (user_id);

-- ============================================================================
-- 5. ROW LEVEL SECURITY (SUPABASE)
-- ============================================================================
-- Pattern: Match profiles.sql and deep_search.sql production setup
-- - Use helper functions (get_user_id, get_user_role) for caching/performance
-- - Include service_role access for backend operations
-- - Separate policies for each operation type
-- - Optimized: Uses denormalized user_id instead of subqueries
-- ============================================================================

ALTER TABLE querier_chats ENABLE ROW LEVEL SECURITY;
ALTER TABLE querier_conversations ENABLE ROW LEVEL SECURITY;
ALTER TABLE querier_conversation_steps ENABLE ROW LEVEL SECURITY;
ALTER TABLE querier_checkpoints ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- CHATS RLS Policies
-- ============================================================================

-- SELECT policy: users see own chats, service_role sees all
DROP POLICY IF EXISTS "Querier chats select policy" ON querier_chats;
CREATE POLICY "Querier chats select policy"
  ON querier_chats FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: users create own chats, service_role can create for any user
DROP POLICY IF EXISTS "Querier chats insert policy" ON querier_chats;
CREATE POLICY "Querier chats insert policy"
  ON querier_chats FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: users update own chats, service_role can update all
DROP POLICY IF EXISTS "Querier chats update policy" ON querier_chats;
CREATE POLICY "Querier chats update policy"
  ON querier_chats FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: users delete own chats, service_role can delete all
DROP POLICY IF EXISTS "Querier chats delete policy" ON querier_chats;
CREATE POLICY "Querier chats delete policy"
  ON querier_chats FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- CONVERSATIONS RLS Policies
-- ============================================================================

-- SELECT policy: users see conversations in their chats, service_role sees all
-- Optimized: Uses denormalized user_id instead of subquery for better performance
DROP POLICY IF EXISTS "Querier conversations select policy" ON querier_conversations;
CREATE POLICY "Querier conversations select policy"
  ON querier_conversations FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: users create conversations in their chats, service_role can create all
DROP POLICY IF EXISTS "Querier conversations insert policy" ON querier_conversations;
CREATE POLICY "Querier conversations insert policy"
  ON querier_conversations FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: users update conversations in their chats, service_role can update all
DROP POLICY IF EXISTS "Querier conversations update policy" ON querier_conversations;
CREATE POLICY "Querier conversations update policy"
  ON querier_conversations FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: users delete conversations in their chats, service_role can delete all
DROP POLICY IF EXISTS "Querier conversations delete policy" ON querier_conversations;
CREATE POLICY "Querier conversations delete policy"
  ON querier_conversations FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- CONVERSATION STEPS RLS Policies
-- ============================================================================

-- SELECT policy: users see steps in their conversations, service_role sees all
-- Optimized: Uses denormalized user_id instead of subquery for better performance
DROP POLICY IF EXISTS "Querier steps select policy" ON querier_conversation_steps;
CREATE POLICY "Querier steps select policy"
  ON querier_conversation_steps FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: users create steps in their conversations, service_role can create all
DROP POLICY IF EXISTS "Querier steps insert policy" ON querier_conversation_steps;
CREATE POLICY "Querier steps insert policy"
  ON querier_conversation_steps FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: users update steps in their conversations, service_role can update all
DROP POLICY IF EXISTS "Querier steps update policy" ON querier_conversation_steps;
CREATE POLICY "Querier steps update policy"
  ON querier_conversation_steps FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: users delete steps in their conversations, service_role can delete all
DROP POLICY IF EXISTS "Querier steps delete policy" ON querier_conversation_steps;
CREATE POLICY "Querier steps delete policy"
  ON querier_conversation_steps FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- CHECKPOINTS RLS Policies
-- ============================================================================

-- SELECT policy: users see checkpoints in their conversations, service_role sees all
-- Optimized: Uses denormalized user_id instead of subquery for better performance
DROP POLICY IF EXISTS "Querier checkpoints select policy" ON querier_checkpoints;
CREATE POLICY "Querier checkpoints select policy"
  ON querier_checkpoints FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: users create checkpoints in their conversations, service_role can create all
DROP POLICY IF EXISTS "Querier checkpoints insert policy" ON querier_checkpoints;
CREATE POLICY "Querier checkpoints insert policy"
  ON querier_checkpoints FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: users update checkpoints in their conversations, service_role can update all
DROP POLICY IF EXISTS "Querier checkpoints update policy" ON querier_checkpoints;
CREATE POLICY "Querier checkpoints update policy"
  ON querier_checkpoints FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: users delete checkpoints in their conversations, service_role can delete all
DROP POLICY IF EXISTS "Querier checkpoints delete policy" ON querier_checkpoints;
CREATE POLICY "Querier checkpoints delete policy"
  ON querier_checkpoints FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- 6. TRIGGERS
-- ============================================================================

-- Trigger: auto-update chat.updated_at
CREATE OR REPLACE FUNCTION update_querier_chat_timestamp()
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

DROP TRIGGER IF EXISTS querier_chats_updated_at ON querier_chats;

CREATE TRIGGER querier_chats_updated_at
BEFORE UPDATE ON querier_chats
FOR EACH ROW
EXECUTE FUNCTION update_querier_chat_timestamp();

-- Trigger: sync user_id from chat to conversation (for denormalization)
-- This ensures user_id is always in sync with the chat's user_id
CREATE OR REPLACE FUNCTION sync_querier_conversation_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- If user_id is not provided, get it from the chat
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM querier_chats
    WHERE chat_id = NEW.chat_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_querier_conversation_user_id_trigger ON querier_conversations;

CREATE TRIGGER sync_querier_conversation_user_id_trigger
BEFORE INSERT OR UPDATE OF chat_id ON querier_conversations
FOR EACH ROW
EXECUTE FUNCTION sync_querier_conversation_user_id();

-- Trigger: sync user_id from conversation to step (for denormalization)
CREATE OR REPLACE FUNCTION sync_querier_step_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- If user_id is not provided, get it from the conversation
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM querier_conversations
    WHERE conversation_id = NEW.conversation_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_querier_step_user_id_trigger ON querier_conversation_steps;

CREATE TRIGGER sync_querier_step_user_id_trigger
BEFORE INSERT OR UPDATE OF conversation_id ON querier_conversation_steps
FOR EACH ROW
EXECUTE FUNCTION sync_querier_step_user_id();

-- Trigger: sync user_id from conversation to checkpoint (for denormalization)
CREATE OR REPLACE FUNCTION sync_querier_checkpoint_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- If user_id is not provided, get it from the conversation
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM querier_conversations
    WHERE conversation_id = NEW.conversation_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_querier_checkpoint_user_id_trigger ON querier_checkpoints;

CREATE TRIGGER sync_querier_checkpoint_user_id_trigger
BEFORE INSERT OR UPDATE OF conversation_id ON querier_checkpoints
FOR EACH ROW
EXECUTE FUNCTION sync_querier_checkpoint_user_id();

COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN; 
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.querier_chats ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_querier_chats_workspace_project_id
  ON public.querier_chats (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.querier_chats ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_querier_chats_project_id
  ON public.querier_chats (project_id);
COMMIT;
