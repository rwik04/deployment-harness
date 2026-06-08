BEGIN;

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

CREATE TABLE IF NOT EXISTS modeler_chats (
  chat_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title text NOT NULL,
  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_modeler_chats_user ON modeler_chats(user_id);
CREATE INDEX IF NOT EXISTS idx_modeler_chats_updated ON modeler_chats(updated_at DESC);

CREATE TABLE IF NOT EXISTS modeler_conversations (
  conversation_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  chat_id uuid NOT NULL REFERENCES modeler_chats(chat_id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  thread_id text NOT NULL UNIQUE,
  title text,
  query text NOT NULL,
  intent text,
  file_ids jsonb DEFAULT '[]'::jsonb,
  executive_summary text,
  analysis text,
  latest_period_summary jsonb,
  derived_metrics jsonb,
  trend_analysis jsonb,
  forecasts jsonb,
  recommendations jsonb,
  chart_data jsonb,
  results_json jsonb,
  status text DEFAULT 'running',
  created_at timestamptz DEFAULT now(),
  finished_at timestamptz
);

CREATE INDEX IF NOT EXISTS idx_modeler_conversations_chat ON modeler_conversations(chat_id);
CREATE INDEX IF NOT EXISTS idx_modeler_conversations_user ON modeler_conversations(user_id);
CREATE INDEX IF NOT EXISTS idx_modeler_conversations_created ON modeler_conversations(created_at DESC);

CREATE TABLE IF NOT EXISTS modeler_conversation_file_sources (
  conversation_id uuid NOT NULL REFERENCES modeler_conversations(conversation_id) ON DELETE CASCADE,
  file_id uuid NOT NULL REFERENCES public.user_files(id) ON DELETE CASCADE,
  display_name text NOT NULL,
  file_type text,
  is_primary boolean DEFAULT false NOT NULL,
  added_at timestamptz DEFAULT now() NOT NULL,
  PRIMARY KEY (conversation_id, file_id)
);

CREATE INDEX IF NOT EXISTS idx_modeler_file_sources_conversation
  ON modeler_conversation_file_sources(conversation_id);
CREATE INDEX IF NOT EXISTS idx_modeler_file_sources_file
  ON modeler_conversation_file_sources(file_id);

ALTER TABLE modeler_chats ENABLE ROW LEVEL SECURITY;
ALTER TABLE modeler_conversations ENABLE ROW LEVEL SECURITY;
ALTER TABLE modeler_conversation_file_sources ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Modeler chats select policy" ON modeler_chats;
CREATE POLICY "Modeler chats select policy"
  ON modeler_chats FOR SELECT
  USING ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler chats insert policy" ON modeler_chats;
CREATE POLICY "Modeler chats insert policy"
  ON modeler_chats FOR INSERT
  WITH CHECK ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler chats update policy" ON modeler_chats;
CREATE POLICY "Modeler chats update policy"
  ON modeler_chats FOR UPDATE
  USING ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role')
  WITH CHECK ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler chats delete policy" ON modeler_chats;
CREATE POLICY "Modeler chats delete policy"
  ON modeler_chats FOR DELETE
  USING ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler conversations select policy" ON modeler_conversations;
CREATE POLICY "Modeler conversations select policy"
  ON modeler_conversations FOR SELECT
  USING ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler conversations insert policy" ON modeler_conversations;
CREATE POLICY "Modeler conversations insert policy"
  ON modeler_conversations FOR INSERT
  WITH CHECK ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler conversations update policy" ON modeler_conversations;
CREATE POLICY "Modeler conversations update policy"
  ON modeler_conversations FOR UPDATE
  USING ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role')
  WITH CHECK ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler conversations delete policy" ON modeler_conversations;
CREATE POLICY "Modeler conversations delete policy"
  ON modeler_conversations FOR DELETE
  USING ((select public.get_user_id()) = user_id OR (select public.get_user_role()) = 'service_role');

DROP POLICY IF EXISTS "Modeler file sources select policy" ON modeler_conversation_file_sources;
CREATE POLICY "Modeler file sources select policy"
  ON modeler_conversation_file_sources FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM modeler_conversations mc
      WHERE mc.conversation_id = modeler_conversation_file_sources.conversation_id
        AND (mc.user_id = (select public.get_user_id()) OR (select public.get_user_role()) = 'service_role')
    )
  );

DROP POLICY IF EXISTS "Modeler file sources insert policy" ON modeler_conversation_file_sources;
CREATE POLICY "Modeler file sources insert policy"
  ON modeler_conversation_file_sources FOR INSERT
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM modeler_conversations mc
      WHERE mc.conversation_id = modeler_conversation_file_sources.conversation_id
        AND (mc.user_id = (select public.get_user_id()) OR (select public.get_user_role()) = 'service_role')
    )
  );

DROP POLICY IF EXISTS "Modeler file sources delete policy" ON modeler_conversation_file_sources;
CREATE POLICY "Modeler file sources delete policy"
  ON modeler_conversation_file_sources FOR DELETE
  USING (
    EXISTS (
      SELECT 1 FROM modeler_conversations mc
      WHERE mc.conversation_id = modeler_conversation_file_sources.conversation_id
        AND (mc.user_id = (select public.get_user_id()) OR (select public.get_user_role()) = 'service_role')
    )
  );

CREATE OR REPLACE FUNCTION update_modeler_chat_timestamp()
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

DROP TRIGGER IF EXISTS modeler_chats_updated_at ON modeler_chats;
CREATE TRIGGER modeler_chats_updated_at
BEFORE UPDATE ON modeler_chats
FOR EACH ROW
EXECUTE FUNCTION update_modeler_chat_timestamp();

COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN; 
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.modeler_chats ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_modeler_chats_workspace_project_id
  ON public.modeler_chats (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.modeler_chats ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_modeler_chats_project_id
  ON public.modeler_chats (project_id);
COMMIT;
