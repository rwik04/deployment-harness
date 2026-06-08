BEGIN;

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

CREATE TABLE IF NOT EXISTS narrator_chats (
  chat_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title text NOT NULL,
  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_narrator_chats_user_id
  ON narrator_chats(user_id);

CREATE INDEX IF NOT EXISTS idx_narrator_chats_updated_at
  ON narrator_chats(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_narrator_chats_user_updated
  ON narrator_chats(user_id, updated_at DESC);

CREATE TABLE IF NOT EXISTS narrator_conversations (
  conversation_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id uuid NOT NULL REFERENCES narrator_chats(chat_id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  thread_id text NOT NULL UNIQUE,
  title text,
  query text NOT NULL,
  instruction text,
  doc_ids jsonb DEFAULT '[]'::jsonb,
  mode text DEFAULT 'mix',
  top_k int DEFAULT 10,
  instance_type text DEFAULT 'memory',
  include_graph_ids boolean DEFAULT true,
  status text DEFAULT 'running',
  answer jsonb,
  analysis text,
  final_answer text,
  sources_json jsonb,
  created_at timestamptz DEFAULT now(),
  finished_at timestamptz,
  CONSTRAINT narrator_conversation_status_check
    CHECK (status IN ('running', 'completed', 'failed', 'cancelled'))
);

CREATE INDEX IF NOT EXISTS idx_narrator_conversations_chat_id
  ON narrator_conversations(chat_id);

CREATE INDEX IF NOT EXISTS idx_narrator_conversations_user_id
  ON narrator_conversations(user_id);

CREATE INDEX IF NOT EXISTS idx_narrator_conversations_chat_created
  ON narrator_conversations(chat_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_narrator_conversations_query_fts
  ON narrator_conversations
  USING gin (to_tsvector('english', query));

ALTER TABLE narrator_chats ENABLE ROW LEVEL SECURITY;
ALTER TABLE narrator_conversations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Narrator chats select policy" ON narrator_chats;
CREATE POLICY "Narrator chats select policy"
  ON narrator_chats FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Narrator chats insert policy" ON narrator_chats;
CREATE POLICY "Narrator chats insert policy"
  ON narrator_chats FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Narrator chats update policy" ON narrator_chats;
CREATE POLICY "Narrator chats update policy"
  ON narrator_chats FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Narrator chats delete policy" ON narrator_chats;
CREATE POLICY "Narrator chats delete policy"
  ON narrator_chats FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Narrator conversations select policy" ON narrator_conversations;
CREATE POLICY "Narrator conversations select policy"
  ON narrator_conversations FOR SELECT
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Narrator conversations insert policy" ON narrator_conversations;
CREATE POLICY "Narrator conversations insert policy"
  ON narrator_conversations FOR INSERT
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Narrator conversations update policy" ON narrator_conversations;
CREATE POLICY "Narrator conversations update policy"
  ON narrator_conversations FOR UPDATE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  )
  WITH CHECK (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

DROP POLICY IF EXISTS "Narrator conversations delete policy" ON narrator_conversations;
CREATE POLICY "Narrator conversations delete policy"
  ON narrator_conversations FOR DELETE
  USING (
    (select public.get_user_id()) = user_id
    OR (select public.get_user_role()) = 'service_role'
  );

CREATE OR REPLACE FUNCTION update_narrator_chat_timestamp()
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

DROP TRIGGER IF EXISTS narrator_chats_updated_at ON narrator_chats;
CREATE TRIGGER narrator_chats_updated_at
BEFORE UPDATE ON narrator_chats
FOR EACH ROW
EXECUTE FUNCTION update_narrator_chat_timestamp();

CREATE OR REPLACE FUNCTION sync_narrator_conversation_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.user_id IS NULL THEN
    SELECT user_id INTO NEW.user_id
    FROM narrator_chats
    WHERE chat_id = NEW.chat_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_narrator_conversation_user_id_trigger ON narrator_conversations;
CREATE TRIGGER sync_narrator_conversation_user_id_trigger
BEFORE INSERT OR UPDATE OF chat_id ON narrator_conversations
FOR EACH ROW
EXECUTE FUNCTION sync_narrator_conversation_user_id();

COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN;
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.narrator_chats ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_narrator_chats_workspace_project_id
  ON public.narrator_chats (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.narrator_chats ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_narrator_chats_project_id
  ON public.narrator_chats (project_id);
COMMIT;
