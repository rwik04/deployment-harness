-- ============================================================================
-- DASH AGENT — PRODUCTION DATABASE SCHEMA
-- Target: Supabase / PostgreSQL
-- Safe to run from scratch
-- ============================================================================
-- Schema for Dashboard Generation Agent with:
-- - Dashboards (main entity with JSONB specs)
-- - Components (granular chart/component tracking)
-- - Edit History (undo/redo with JSON patches)
-- - Chat Messages (conversational editing)
-- - Snapshots (version control)
-- - Generation Tasks (async task tracking)
-- - CSV Sources (links to existing user_files table)
-- ============================================================================

BEGIN;

-- ============================================================================
-- EXTENSIONS
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================================
-- ENUM TYPES
-- ============================================================================

-- Dashboard status options
DO $$ BEGIN
    CREATE TYPE dashboard_status AS ENUM (
        'draft',
        'active',
        'archived',
        'failed'
    );
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- Generation task status
DO $$ BEGIN
    CREATE TYPE generation_status AS ENUM (
        'pending',
        'running',
        'completed',
        'failed',
        'cancelled'
    );
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- ============================================================================
-- EXTEND USER_FILES TABLE FOR DASH CSV TRACKING
-- ============================================================================
-- Reuse existing user_files table instead of creating dash_csv_uploads
-- Add dashboard-specific columns if they don't exist

DO $$ 
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns 
                   WHERE table_schema = 'public' 
                   AND table_name = 'user_files' 
                   AND column_name = 'session_id') THEN
        ALTER TABLE public.user_files 
        ADD COLUMN session_id uuid;
    END IF;
    
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns 
                   WHERE table_schema = 'public' 
                   AND table_name = 'user_files' 
                   AND column_name = 'expires_at') THEN
        ALTER TABLE public.user_files 
        ADD COLUMN expires_at timestamptz;
    END IF;
END $$;

-- Index for CSV cleanup
CREATE INDEX IF NOT EXISTS idx_user_files_expires 
    ON public.user_files(expires_at) 
    WHERE expires_at IS NOT NULL;

-- ============================================================================
-- 1. DASHBOARDS TABLE (Main entity)
-- ============================================================================

CREATE TABLE IF NOT EXISTS dash_dashboards (
    dashboard_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Dashboard info
    title text NOT NULL,
    description text,
    
    -- Complete dashboard specification (JSONB for performance)
    dashboard_spec jsonb NOT NULL,
    spec_hash text NOT NULL,  -- SHA256 for change detection
    
    -- Versioning
    version integer DEFAULT 1 NOT NULL,
    
    -- Status tracking
    status dashboard_status DEFAULT 'draft' NOT NULL,
    
    -- Timestamps
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    
    -- Additional metadata
    metadata jsonb DEFAULT '{}'::jsonb,
    
    -- Constraints
    CONSTRAINT title_length CHECK (char_length(title) > 0 AND char_length(title) <= 255)
);

-- ============================================================================
-- 2. DASHBOARD COMPONENTS TABLE (Granular tracking)
-- ============================================================================

CREATE TABLE IF NOT EXISTS dash_components (
    component_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    dashboard_id uuid NOT NULL REFERENCES dash_dashboards(dashboard_id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Component specification (JSONB)
    component_spec jsonb NOT NULL,
    spec_hash text NOT NULL,
    
    -- Component metadata
    component_type text NOT NULL,  -- Chart, Card, Statistic, Table, etc.
    parent_id uuid REFERENCES dash_components(component_id) ON DELETE CASCADE,  -- For nested components
    display_order integer DEFAULT 0 NOT NULL,
    
    -- Versioning
    version integer DEFAULT 1 NOT NULL,
    
    -- Timestamps
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    
    -- Constraints
    CONSTRAINT display_order_positive CHECK (display_order >= 0)
);

-- ============================================================================
-- 3. EDIT HISTORY TABLE (Undo/Redo with JSON Patches)
-- ============================================================================

CREATE TABLE IF NOT EXISTS dash_edit_history (
    edit_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    dashboard_id uuid NOT NULL REFERENCES dash_dashboards(dashboard_id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Edit request
    user_request text NOT NULL,
    edit_type text NOT NULL,  -- chat | direct | bulk
    
    -- Operation details
    operation text NOT NULL,  -- update_chart | change_visualization | update_filters
    target_components jsonb DEFAULT '[]'::jsonb,  -- Array of component_ids affected
    
    -- JSON Patches (RFC 6902) - stored as JSONB for querying
    forward_patch jsonb NOT NULL,  -- old → new
    reverse_patch jsonb NOT NULL,  -- new → old (for undo)
    
    -- Optional: Periodic full snapshots for recovery
    snapshot_spec jsonb,
    
    -- LLM reasoning
    reasoning text,
    
    -- Status
    is_undone boolean DEFAULT false NOT NULL,
    undo_timestamp timestamptz,
    
    -- Metadata
    timestamp timestamptz DEFAULT now() NOT NULL,
    execution_time_ms integer,
    
    -- Constraints
    CONSTRAINT edit_type_check CHECK (edit_type IN ('chat', 'direct', 'bulk')),
    CONSTRAINT execution_time_positive CHECK (execution_time_ms IS NULL OR execution_time_ms >= 0)
);

-- ============================================================================
-- 4. CHAT MESSAGES TABLE (Conversational editing)
-- ============================================================================

CREATE TABLE IF NOT EXISTS dash_chat_messages (
    message_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    dashboard_id uuid NOT NULL REFERENCES dash_dashboards(dashboard_id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Message content
    role text NOT NULL,  -- user | assistant | system
    content text NOT NULL,
    
    -- Context
    related_edit_id uuid REFERENCES dash_edit_history(edit_id) ON DELETE SET NULL,
    
    -- Timestamp
    timestamp timestamptz DEFAULT now() NOT NULL,
    
    -- Constraints
    CONSTRAINT role_check CHECK (role IN ('user', 'assistant', 'system')),
    CONSTRAINT content_not_empty CHECK (char_length(content) > 0)
);

-- ============================================================================
-- 5. SNAPSHOTS TABLE (Version control checkpoints)
-- ============================================================================

CREATE TABLE IF NOT EXISTS dash_snapshots (
    snapshot_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    dashboard_id uuid NOT NULL REFERENCES dash_dashboards(dashboard_id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Version tracking
    version integer NOT NULL,
    
    -- Complete state (JSONB)
    complete_state jsonb NOT NULL,
    state_hash text NOT NULL,
    
    -- Metadata
    checkpoint_type text DEFAULT 'auto' NOT NULL,  -- manual | auto | export | rollback
    description text,
    created_at timestamptz DEFAULT now() NOT NULL,
    created_by text,
    
    -- Constraints
    CONSTRAINT checkpoint_type_check CHECK (checkpoint_type IN ('manual', 'auto', 'export', 'rollback')),
    CONSTRAINT version_positive CHECK (version > 0),
    UNIQUE (dashboard_id, version)
);

-- ============================================================================
-- 6. GENERATION TASKS TABLE (Async task tracking)
-- ============================================================================

CREATE TABLE IF NOT EXISTS dash_generation_tasks (
    task_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    dashboard_id uuid REFERENCES dash_dashboards(dashboard_id) ON DELETE SET NULL,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Request details
    query text NOT NULL,
    instruction text,
    
    -- CSV file references (array of file_ids from user_files)
    csv_file_ids jsonb DEFAULT '[]'::jsonb,
    
    -- Status tracking
    status generation_status DEFAULT 'running' NOT NULL,
    progress text,
    error text,
    
    -- Result metadata
    result_metadata jsonb DEFAULT '{}'::jsonb,
    
    -- Timestamps
    started_at timestamptz DEFAULT now() NOT NULL,
    completed_at timestamptz,
    
    -- Constraints
    CONSTRAINT status_check CHECK (status IN ('running', 'completed', 'failed', 'cancelled')),
    CONSTRAINT query_not_empty CHECK (char_length(query) > 0)
);

-- ============================================================================
-- 7. DASHBOARD-CSV SOURCES JUNCTION TABLE
-- ============================================================================
-- Links dashboards to CSV files (stored in user_files table)

CREATE TABLE IF NOT EXISTS dash_dashboard_csv_sources (
    dashboard_id uuid NOT NULL REFERENCES dash_dashboards(dashboard_id) ON DELETE CASCADE,
    file_id uuid NOT NULL REFERENCES public.user_files(id) ON DELETE CASCADE,
    
    -- Dashboard-specific metadata
    csv_id text NOT NULL,  -- Logical ID used in dashboard spec ("sales_data", "inventory")
    display_name text NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    
    added_at timestamptz DEFAULT now() NOT NULL,
    
    PRIMARY KEY (dashboard_id, file_id),
    
    -- Constraints
    CONSTRAINT csv_id_not_empty CHECK (char_length(csv_id) > 0),
    CONSTRAINT display_name_not_empty CHECK (char_length(display_name) > 0)
);

CREATE TABLE IF NOT EXISTS dash_dashboard_data_sources (
    dashboard_id uuid NOT NULL REFERENCES dash_dashboards(dashboard_id) ON DELETE CASCADE,
    storage_file_id uuid NOT NULL REFERENCES public.user_files(id) ON DELETE CASCADE,
    data_source_id text NOT NULL,
    display_name text NOT NULL,
    source_kind text NOT NULL CHECK (source_kind IN ('uploaded', 'derived')),
    source_data_source_id text,
    chart_id text,
    columns jsonb,
    row_count integer,
    is_primary boolean DEFAULT false NOT NULL,
    added_at timestamptz DEFAULT now() NOT NULL,
    PRIMARY KEY (dashboard_id, data_source_id),
    CONSTRAINT data_source_id_not_empty CHECK (char_length(data_source_id) > 0),
    CONSTRAINT data_source_display_name_not_empty CHECK (char_length(display_name) > 0)
);

-- ============================================================================
-- INDEXES
-- ============================================================================

-- Dashboards indexes
CREATE INDEX IF NOT EXISTS idx_dashboards_user_id ON dash_dashboards(user_id);
CREATE INDEX IF NOT EXISTS idx_dashboards_user_updated ON dash_dashboards(user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_dashboards_status ON dash_dashboards(status);
CREATE INDEX IF NOT EXISTS idx_dashboards_created ON dash_dashboards(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_dashboards_spec_hash ON dash_dashboards(spec_hash);
CREATE INDEX IF NOT EXISTS idx_dashboards_title_fts ON dash_dashboards USING gin (to_tsvector('english', title));
CREATE INDEX IF NOT EXISTS idx_dashboards_spec_gin ON dash_dashboards USING gin (dashboard_spec);

-- Components indexes
CREATE INDEX IF NOT EXISTS idx_components_dashboard_id ON dash_components(dashboard_id);
CREATE INDEX IF NOT EXISTS idx_components_dashboard_order ON dash_components(dashboard_id, display_order);
CREATE INDEX IF NOT EXISTS idx_components_user_id ON dash_components(user_id);
CREATE INDEX IF NOT EXISTS idx_components_type ON dash_components(component_type);
CREATE INDEX IF NOT EXISTS idx_components_parent ON dash_components(parent_id) WHERE parent_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_components_spec_gin ON dash_components USING gin (component_spec);

-- Edit history indexes
CREATE INDEX IF NOT EXISTS idx_edits_dashboard_id ON dash_edit_history(dashboard_id);
CREATE INDEX IF NOT EXISTS idx_edits_dashboard_time ON dash_edit_history(dashboard_id, timestamp DESC);
CREATE INDEX IF NOT EXISTS idx_edits_user_id ON dash_edit_history(user_id);
CREATE INDEX IF NOT EXISTS idx_edits_timestamp ON dash_edit_history(timestamp DESC);
CREATE INDEX IF NOT EXISTS idx_edits_operation ON dash_edit_history(operation);
CREATE INDEX IF NOT EXISTS idx_edits_not_undone ON dash_edit_history(dashboard_id, timestamp DESC) WHERE is_undone = false;
CREATE INDEX IF NOT EXISTS idx_edits_request_fts ON dash_edit_history USING gin (to_tsvector('english', user_request));

-- Chat messages indexes
CREATE INDEX IF NOT EXISTS idx_chat_dashboard_id ON dash_chat_messages(dashboard_id);
CREATE INDEX IF NOT EXISTS idx_chat_dashboard_time ON dash_chat_messages(dashboard_id, timestamp ASC);
CREATE INDEX IF NOT EXISTS idx_chat_user_id ON dash_chat_messages(user_id);
CREATE INDEX IF NOT EXISTS idx_chat_role ON dash_chat_messages(role);
CREATE INDEX IF NOT EXISTS idx_chat_edit ON dash_chat_messages(related_edit_id) WHERE related_edit_id IS NOT NULL;

-- Snapshots indexes
CREATE INDEX IF NOT EXISTS idx_snapshots_dashboard_id ON dash_snapshots(dashboard_id);
CREATE INDEX IF NOT EXISTS idx_snapshots_dashboard_version ON dash_snapshots(dashboard_id, version DESC);
CREATE INDEX IF NOT EXISTS idx_snapshots_user_id ON dash_snapshots(user_id);
CREATE INDEX IF NOT EXISTS idx_snapshots_created ON dash_snapshots(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_snapshots_state_hash ON dash_snapshots(state_hash);

-- Generation tasks indexes
CREATE INDEX IF NOT EXISTS idx_tasks_dashboard_id ON dash_generation_tasks(dashboard_id) WHERE dashboard_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_tasks_user_id ON dash_generation_tasks(user_id);
CREATE INDEX IF NOT EXISTS idx_tasks_user_status ON dash_generation_tasks(user_id, status, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_tasks_status ON dash_generation_tasks(status);
CREATE INDEX IF NOT EXISTS idx_tasks_started ON dash_generation_tasks(started_at DESC);
CREATE INDEX IF NOT EXISTS idx_tasks_running ON dash_generation_tasks(user_id, started_at DESC) WHERE status = 'running';

-- Dashboard-CSV sources indexes
CREATE INDEX IF NOT EXISTS idx_csv_sources_dashboard ON dash_dashboard_csv_sources(dashboard_id);
CREATE INDEX IF NOT EXISTS idx_csv_sources_file ON dash_dashboard_csv_sources(file_id);
CREATE INDEX IF NOT EXISTS idx_csv_sources_primary ON dash_dashboard_csv_sources(dashboard_id, is_primary) WHERE is_primary = true;
CREATE INDEX IF NOT EXISTS idx_data_sources_dashboard ON dash_dashboard_data_sources(dashboard_id);
CREATE INDEX IF NOT EXISTS idx_data_sources_file ON dash_dashboard_data_sources(storage_file_id);
CREATE INDEX IF NOT EXISTS idx_data_sources_kind ON dash_dashboard_data_sources(dashboard_id, source_kind);
CREATE INDEX IF NOT EXISTS idx_data_sources_primary ON dash_dashboard_data_sources(dashboard_id, is_primary) WHERE is_primary = true;

-- ============================================================================
-- ROW LEVEL SECURITY (Supabase-safe pattern)
-- ============================================================================

ALTER TABLE dash_dashboards ENABLE ROW LEVEL SECURITY;
ALTER TABLE dash_components ENABLE ROW LEVEL SECURITY;
ALTER TABLE dash_edit_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE dash_chat_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE dash_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE dash_generation_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE dash_dashboard_csv_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE dash_dashboard_data_sources ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- DASHBOARDS RLS POLICIES
-- ============================================================================

DROP POLICY IF EXISTS "Dashboards select policy" ON dash_dashboards;
CREATE POLICY "Dashboards select policy"
    ON dash_dashboards FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Dashboards insert policy" ON dash_dashboards;
CREATE POLICY "Dashboards insert policy"
    ON dash_dashboards FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Dashboards update policy" ON dash_dashboards;
CREATE POLICY "Dashboards update policy"
    ON dash_dashboards FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Dashboards delete policy" ON dash_dashboards;
CREATE POLICY "Dashboards delete policy"
    ON dash_dashboards FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- COMPONENTS RLS POLICIES
-- ============================================================================

DROP POLICY IF EXISTS "Components select policy" ON dash_components;
CREATE POLICY "Components select policy"
    ON dash_components FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Components insert policy" ON dash_components;
CREATE POLICY "Components insert policy"
    ON dash_components FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Components update policy" ON dash_components;
CREATE POLICY "Components update policy"
    ON dash_components FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Components delete policy" ON dash_components;
CREATE POLICY "Components delete policy"
    ON dash_components FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- EDIT HISTORY RLS POLICIES
-- ============================================================================

DROP POLICY IF EXISTS "Edit history select policy" ON dash_edit_history;
CREATE POLICY "Edit history select policy"
    ON dash_edit_history FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Edit history insert policy" ON dash_edit_history;
CREATE POLICY "Edit history insert policy"
    ON dash_edit_history FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Edit history update policy" ON dash_edit_history;
CREATE POLICY "Edit history update policy"
    ON dash_edit_history FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Edit history delete policy" ON dash_edit_history;
CREATE POLICY "Edit history delete policy"
    ON dash_edit_history FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- CHAT MESSAGES RLS POLICIES
-- ============================================================================

DROP POLICY IF EXISTS "Chat messages select policy" ON dash_chat_messages;
CREATE POLICY "Chat messages select policy"
    ON dash_chat_messages FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Chat messages insert policy" ON dash_chat_messages;
CREATE POLICY "Chat messages insert policy"
    ON dash_chat_messages FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Chat messages update policy" ON dash_chat_messages;
CREATE POLICY "Chat messages update policy"
    ON dash_chat_messages FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Chat messages delete policy" ON dash_chat_messages;
CREATE POLICY "Chat messages delete policy"
    ON dash_chat_messages FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- SNAPSHOTS RLS POLICIES
-- ============================================================================

DROP POLICY IF EXISTS "Snapshots select policy" ON dash_snapshots;
CREATE POLICY "Snapshots select policy"
    ON dash_snapshots FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Snapshots insert policy" ON dash_snapshots;
CREATE POLICY "Snapshots insert policy"
    ON dash_snapshots FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Snapshots update policy" ON dash_snapshots;
CREATE POLICY "Snapshots update policy"
    ON dash_snapshots FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Snapshots delete policy" ON dash_snapshots;
CREATE POLICY "Snapshots delete policy"
    ON dash_snapshots FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- GENERATION TASKS RLS POLICIES
-- ============================================================================

DROP POLICY IF EXISTS "Generation tasks select policy" ON dash_generation_tasks;
CREATE POLICY "Generation tasks select policy"
    ON dash_generation_tasks FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Generation tasks insert policy" ON dash_generation_tasks;
CREATE POLICY "Generation tasks insert policy"
    ON dash_generation_tasks FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Generation tasks update policy" ON dash_generation_tasks;
CREATE POLICY "Generation tasks update policy"
    ON dash_generation_tasks FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

DROP POLICY IF EXISTS "Generation tasks delete policy" ON dash_generation_tasks;
CREATE POLICY "Generation tasks delete policy"
    ON dash_generation_tasks FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- DASHBOARD-CSV SOURCES RLS POLICIES
-- ============================================================================

DROP POLICY IF EXISTS "Dashboard CSV sources select policy" ON dash_dashboard_csv_sources;
CREATE POLICY "Dashboard CSV sources select policy"
    ON dash_dashboard_csv_sources FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_csv_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

DROP POLICY IF EXISTS "Dashboard CSV sources insert policy" ON dash_dashboard_csv_sources;
CREATE POLICY "Dashboard CSV sources insert policy"
    ON dash_dashboard_csv_sources FOR INSERT
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_csv_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

DROP POLICY IF EXISTS "Dashboard CSV sources update policy" ON dash_dashboard_csv_sources;
CREATE POLICY "Dashboard CSV sources update policy"
    ON dash_dashboard_csv_sources FOR UPDATE
    USING (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_csv_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_csv_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

DROP POLICY IF EXISTS "Dashboard CSV sources delete policy" ON dash_dashboard_csv_sources;
CREATE POLICY "Dashboard CSV sources delete policy"
    ON dash_dashboard_csv_sources FOR DELETE
    USING (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_csv_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

DROP POLICY IF EXISTS "Dashboard data sources select policy" ON dash_dashboard_data_sources;
CREATE POLICY "Dashboard data sources select policy"
    ON dash_dashboard_data_sources FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_data_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

DROP POLICY IF EXISTS "Dashboard data sources insert policy" ON dash_dashboard_data_sources;
CREATE POLICY "Dashboard data sources insert policy"
    ON dash_dashboard_data_sources FOR INSERT
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_data_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

DROP POLICY IF EXISTS "Dashboard data sources update policy" ON dash_dashboard_data_sources;
CREATE POLICY "Dashboard data sources update policy"
    ON dash_dashboard_data_sources FOR UPDATE
    USING (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_data_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_data_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

DROP POLICY IF EXISTS "Dashboard data sources delete policy" ON dash_dashboard_data_sources;
CREATE POLICY "Dashboard data sources delete policy"
    ON dash_dashboard_data_sources FOR DELETE
    USING (
        EXISTS (
            SELECT 1 FROM dash_dashboards
            WHERE dashboard_id = dash_dashboard_data_sources.dashboard_id
            AND ((select public.get_user_id()) = user_id
                 OR (select public.get_user_role()) = 'service_role')
        )
    );

-- ============================================================================
-- TRIGGERS
-- ============================================================================

-- Auto-update updated_at timestamp for dashboards
CREATE OR REPLACE FUNCTION update_dashboard_timestamp()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS dashboards_updated_at ON dash_dashboards;
CREATE TRIGGER dashboards_updated_at
    BEFORE UPDATE ON dash_dashboards
    FOR EACH ROW
    EXECUTE FUNCTION update_dashboard_timestamp();

-- Auto-update updated_at timestamp for components
CREATE OR REPLACE FUNCTION update_component_timestamp()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS components_updated_at ON dash_components;
CREATE TRIGGER components_updated_at
    BEFORE UPDATE ON dash_components
    FOR EACH ROW
    EXECUTE FUNCTION update_component_timestamp();

-- Auto-increment version on dashboard spec update
CREATE OR REPLACE FUNCTION increment_dashboard_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF OLD.dashboard_spec IS DISTINCT FROM NEW.dashboard_spec THEN
        NEW.version := OLD.version + 1;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS dashboard_version_increment ON dash_dashboards;
CREATE TRIGGER dashboard_version_increment
    BEFORE UPDATE OF dashboard_spec ON dash_dashboards
    FOR EACH ROW
    EXECUTE FUNCTION increment_dashboard_version();

-- Auto-increment version on component spec update
CREATE OR REPLACE FUNCTION increment_component_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF OLD.component_spec IS DISTINCT FROM NEW.component_spec THEN
        NEW.version := OLD.version + 1;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS component_version_increment ON dash_components;
CREATE TRIGGER component_version_increment
    BEFORE UPDATE OF component_spec ON dash_components
    FOR EACH ROW
    EXECUTE FUNCTION increment_component_version();

-- Sync user_id from dashboard to components
CREATE OR REPLACE FUNCTION sync_component_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    -- If user_id is not provided, get it from the dashboard
    IF NEW.user_id IS NULL THEN
        SELECT user_id INTO NEW.user_id
        FROM dash_dashboards
        WHERE dashboard_id = NEW.dashboard_id;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sync_component_user_id_trigger ON dash_components;
CREATE TRIGGER sync_component_user_id_trigger
    BEFORE INSERT OR UPDATE OF dashboard_id ON dash_components
    FOR EACH ROW
    EXECUTE FUNCTION sync_component_user_id();

-- Sync user_id from dashboard to other related tables
CREATE OR REPLACE FUNCTION sync_dashboard_user_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.user_id IS NULL THEN
        SELECT user_id INTO NEW.user_id
        FROM dash_dashboards
        WHERE dashboard_id = NEW.dashboard_id;
    END IF;
    RETURN NEW;
END;
$$;

-- Apply to edit_history
DROP TRIGGER IF EXISTS sync_edit_history_user_id ON dash_edit_history;
CREATE TRIGGER sync_edit_history_user_id
    BEFORE INSERT OR UPDATE OF dashboard_id ON dash_edit_history
    FOR EACH ROW
    EXECUTE FUNCTION sync_dashboard_user_id();

-- Apply to chat_messages
DROP TRIGGER IF EXISTS sync_chat_messages_user_id ON dash_chat_messages;
CREATE TRIGGER sync_chat_messages_user_id
    BEFORE INSERT OR UPDATE OF dashboard_id ON dash_chat_messages
    FOR EACH ROW
    EXECUTE FUNCTION sync_dashboard_user_id();

-- Apply to snapshots
DROP TRIGGER IF EXISTS sync_snapshots_user_id ON dash_snapshots;
CREATE TRIGGER sync_snapshots_user_id
    BEFORE INSERT OR UPDATE OF dashboard_id ON dash_snapshots
    FOR EACH ROW
    EXECUTE FUNCTION sync_dashboard_user_id();

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================

-- Cleanup expired CSV uploads (reuses user_files table)
CREATE OR REPLACE FUNCTION cleanup_expired_csv_uploads()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    deleted_count integer;
BEGIN
    -- Delete expired uploads from user_files
    WITH deleted AS (
        DELETE FROM public.user_files
        WHERE expires_at IS NOT NULL 
          AND expires_at < now()
          AND file_type LIKE 'text/csv%'
        RETURNING storage_path
    )
    SELECT count(*) INTO deleted_count FROM deleted;
    
    -- Storage cleanup happens via existing trigger (on_user_file_deleted)
    
    RETURN deleted_count;
END;
$$;

-- Auto-fail stale generation tasks (tasks running > 2 hours)
CREATE OR REPLACE FUNCTION fail_stale_generation_tasks()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    updated_count integer;
BEGIN
    WITH updated AS (
        UPDATE dash_generation_tasks
        SET status = 'failed',
            error = 'Task timeout: exceeded 2 hour limit',
            completed_at = now()
        WHERE status = 'running'
          AND started_at < now() - interval '2 hours'
        RETURNING task_id
    )
    SELECT count(*) INTO updated_count FROM updated;
    
    RETURN updated_count;
END;
$$;

COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN;  
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.dash_dashboards ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_dash_dashboards_workspace_project_id
  ON public.dash_dashboards (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.dash_dashboards ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_dash_dashboards_project_id
  ON public.dash_dashboards (project_id);
COMMIT;
