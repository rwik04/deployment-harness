-- ============================================================================
-- DEEP RESEARCH AGENT — SIMPLIFIED PRODUCTION DATABASE SCHEMA
-- Target: Supabase / PostgreSQL
-- Safe to run from scratch
-- ============================================================================
-- Simplified schema with only essential tables:
-- - Chats (workspaces)
-- - Conversations (research runs + results)
-- ============================================================================

BEGIN;

-- ============================================================================
-- EXTENSIONS
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================================
-- 1. CHATS (Long-lived research workspaces)
-- ============================================================================

CREATE TABLE IF NOT EXISTS deep_search_chats (
  chat_id     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title       text NOT NULL,
  metadata    jsonb DEFAULT '{}'::jsonb,
  created_at  timestamptz DEFAULT now(),
  updated_at  timestamptz DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_chats_user_id
  ON deep_search_chats(user_id);

CREATE INDEX IF NOT EXISTS idx_chats_updated_at
  ON deep_search_chats(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_chats_title_fts
  ON deep_search_chats
  USING gin (to_tsvector('english', title));

-- ============================================================================
-- 2. CONVERSATIONS (1 LangGraph thread = 1 conversation)
-- ============================================================================

CREATE TABLE IF NOT EXISTS deep_search_conversations (
  conversation_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id         uuid NOT NULL REFERENCES deep_search_chats(chat_id) ON DELETE CASCADE,
  user_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  thread_id       text NOT NULL UNIQUE,
  title           text,
  query           text NOT NULL,
  instruction     text,
  status          text DEFAULT 'running',
  
  -- Final results (populated when status = 'completed')
  markdown_report text,
  final_answer    text,
  sources_json    jsonb,
  report_s3_path  text,
  result_metadata jsonb DEFAULT '{}'::jsonb,
  
  created_at      timestamptz DEFAULT now(),
  updated_at      timestamptz DEFAULT now(),
  finished_at     timestamptz,

  -- Status constraint for data integrity
  CONSTRAINT conversation_status_check
    CHECK (status IN ('running', 'completed', 'failed', 'cancelled'))
);

CREATE INDEX IF NOT EXISTS idx_conversations_chat_id
  ON deep_search_conversations(chat_id);

CREATE INDEX IF NOT EXISTS idx_conversations_user_id
  ON deep_search_conversations(user_id);

CREATE INDEX IF NOT EXISTS idx_conversations_thread_id
  ON deep_search_conversations(thread_id);

CREATE INDEX IF NOT EXISTS idx_conversations_created_at
  ON deep_search_conversations(created_at DESC);

CREATE INDEX IF NOT EXISTS idx_conversations_query_fts
  ON deep_search_conversations
  USING gin (to_tsvector('english', query));

CREATE INDEX IF NOT EXISTS idx_conversations_status
  ON deep_search_conversations(status);

CREATE INDEX IF NOT EXISTS idx_conversations_sources_fts
  ON deep_search_conversations
  USING gin (sources_json);

-- Composite indexes for common query patterns
CREATE INDEX IF NOT EXISTS idx_conversations_chat_status
  ON deep_search_conversations(chat_id, status);

CREATE INDEX IF NOT EXISTS idx_conversations_chat_created
  ON deep_search_conversations(chat_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_chats_user_updated
  ON deep_search_chats(user_id, updated_at DESC);

-- Partial index for active conversations
CREATE INDEX IF NOT EXISTS idx_conversations_running
  ON deep_search_conversations(chat_id, created_at DESC)
  WHERE status = 'running';

-- ============================================================================
-- 3. ROW LEVEL SECURITY (Supabase-safe)
-- ============================================================================
-- Pattern: Match profiles.sql production setup
-- - Use helper functions (get_user_id, get_user_role) for caching/performance
-- - Include service_role access for backend operations
-- - Separate policies for each operation type
-- ============================================================================

ALTER TABLE deep_search_chats ENABLE ROW LEVEL SECURITY;
ALTER TABLE deep_search_conversations ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- CHATS RLS Policies
-- ============================================================================

-- SELECT policy: users see own chats, service_role sees all
DROP POLICY IF EXISTS "Chats select policy" ON deep_search_chats;
CREATE POLICY "Chats select policy"
  ON deep_search_chats FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: users create own chats, service_role can create for any user
DROP POLICY IF EXISTS "Chats insert policy" ON deep_search_chats;
CREATE POLICY "Chats insert policy"
  ON deep_search_chats FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: users update own chats, service_role can update all
DROP POLICY IF EXISTS "Chats update policy" ON deep_search_chats;
CREATE POLICY "Chats update policy"
  ON deep_search_chats FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: users delete own chats, service_role can delete all
DROP POLICY IF EXISTS "Chats delete policy" ON deep_search_chats;
CREATE POLICY "Chats delete policy"
  ON deep_search_chats FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- CONVERSATIONS RLS Policies
-- ============================================================================

-- SELECT policy: users see conversations in their chats, service_role sees all
-- Optimized: Uses denormalized user_id instead of subquery for better performance
DROP POLICY IF EXISTS "Conversations select policy" ON deep_search_conversations;
CREATE POLICY "Conversations select policy"
  ON deep_search_conversations FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- INSERT policy: users create conversations in their chats, service_role can create all
-- Optimized: Uses denormalized user_id instead of subquery for better performance
DROP POLICY IF EXISTS "Conversations insert policy" ON deep_search_conversations;
CREATE POLICY "Conversations insert policy"
  ON deep_search_conversations FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- UPDATE policy: users update conversations in their chats, service_role can update all
-- Optimized: Uses denormalized user_id instead of subquery for better performance
DROP POLICY IF EXISTS "Conversations update policy" ON deep_search_conversations;
CREATE POLICY "Conversations update policy"
  ON deep_search_conversations FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- DELETE policy: users delete conversations in their chats, service_role can delete all
-- Optimized: Uses denormalized user_id instead of subquery for better performance
DROP POLICY IF EXISTS "Conversations delete policy" ON deep_search_conversations;
CREATE POLICY "Conversations delete policy"
  ON deep_search_conversations FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

-- ============================================================================
-- 4. TRIGGERS
-- ============================================================================

-- Trigger: auto-update chat.updated_at
CREATE OR REPLACE FUNCTION update_chat_timestamp()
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

DROP TRIGGER IF EXISTS chats_updated_at ON deep_search_chats;

CREATE TRIGGER chats_updated_at
BEFORE UPDATE ON deep_search_chats
FOR EACH ROW
EXECUTE FUNCTION update_chat_timestamp();

-- Trigger: sync user_id from chat to conversation (for denormalization)
-- This ensures user_id is always in sync with the chat's user_id
CREATE OR REPLACE FUNCTION sync_conversation_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = 'public'
AS $$
BEGIN
  -- If user_id is not provided, get it from the chat
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM public.deep_search_chats
    WHERE chat_id = NEW.chat_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_conversation_user_id_trigger ON deep_search_conversations;

CREATE TRIGGER sync_conversation_user_id_trigger
BEFORE INSERT OR UPDATE OF chat_id ON deep_search_conversations
FOR EACH ROW
EXECUTE FUNCTION sync_conversation_user_id();

COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN; 
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.deep_search_chats ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_deep_search_chats_workspace_project_id
  ON public.deep_search_chats (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.deep_search_chats ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_deep_search_chats_project_id
  ON public.deep_search_chats (project_id);
COMMIT;
