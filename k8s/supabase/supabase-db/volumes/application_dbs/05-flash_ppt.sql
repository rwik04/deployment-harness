-- ============================================================================
-- FLASH PPT AGENT — PRODUCTION DATABASE SCHEMA
-- Target: Supabase / PostgreSQL
-- Safe to run from scratch
-- ============================================================================
-- Schema for PPT Generation Agent with:
-- - Presentations (main entity with JSONB specs)
-- - Slides (individual slide content and layouts)
-- - Assets (images, icons with Supabase Storage paths)
-- - Presentation Layout Codes (custom TSX/React layouts)
-- - Templates (reusable presentation templates)
-- - Webhook Subscriptions (async notifications)
-- - Async Tasks (background job tracking)
-- - Icons (vector search with pgvector)
-- - Key-Value Store (user configuration)
-- ============================================================================
-- RLS Pattern (matches profiles.sql / deep_search.sql):
-- - Inline service_role check in each policy via OR clause
-- - Use (select public.get_user_id()) and (select public.get_user_role())
--   to avoid per-row re-evaluation (auth_rls_initplan fix)
-- - No separate "Service role FOR ALL" policies (multiple_permissive fix)
-- ============================================================================

BEGIN;

-- ============================================================================
-- EXTENSIONS
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "vector" SCHEMA extensions; -- pgvector in extensions schema (not public)

-- ============================================================================
-- ENUM TYPES
-- ============================================================================

-- Presentation tone options
DO $$ BEGIN
    CREATE TYPE presentation_tone AS ENUM (
        'formal',
        'casual',
        'professional',
        'friendly',
        'technical',
        'creative'
    );
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- Presentation verbosity levels
DO $$ BEGIN
    CREATE TYPE presentation_verbosity AS ENUM (
        'concise',
        'moderate',
        'detailed'
    );
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- Async task status
DO $$ BEGIN
    CREATE TYPE task_status AS ENUM (
        'pending',
        'processing',
        'completed',
        'failed',
        'cancelled'
    );
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- Asset scope (user / presentation / global)
DO $$ BEGIN
    CREATE TYPE asset_scope_type AS ENUM (
        'user',
        'presentation',
        'global'
    );
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================
-- NOTE: get_user_role() and get_user_id() are defined in profiles.sql.
--       They are NOT duplicated here. This file depends on profiles.sql
--       being executed first.
-- ============================================================================

-- Auto-update updated_at timestamp
CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$;

-- ============================================================================
-- PRESENTATIONS TABLE
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_presentations (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Core presentation data
    content TEXT NOT NULL,
    n_slides INTEGER NOT NULL,
    language TEXT NOT NULL DEFAULT 'en',
    title TEXT,
    
    -- JSON fields
    file_paths JSONB DEFAULT '[]'::jsonb,
    outlines JSONB,
    layout JSONB,
    structure JSONB,
    metadata JSONB DEFAULT '{}'::jsonb,
    
    -- Generation parameters
    instructions TEXT,
    tone presentation_tone,
    verbosity presentation_verbosity,
    include_table_of_contents BOOLEAN DEFAULT FALSE,
    include_title_slide BOOLEAN DEFAULT TRUE,
    web_search BOOLEAN DEFAULT FALSE,
    
    -- Timestamps
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.flash_presentations
    ADD COLUMN IF NOT EXISTS metadata JSONB DEFAULT '{}'::jsonb;

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_presentations_user 
    ON public.flash_presentations(user_id);
CREATE INDEX IF NOT EXISTS idx_flash_presentations_created 
    ON public.flash_presentations(user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_flash_presentations_title 
    ON public.flash_presentations USING gin(to_tsvector('english', COALESCE(title, '')));

-- Trigger for updated_at
DROP TRIGGER IF EXISTS flash_presentations_updated_at ON public.flash_presentations;
CREATE TRIGGER flash_presentations_updated_at
    BEFORE UPDATE ON public.flash_presentations
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

-- RLS Policies (inline service_role check — matches profiles.sql pattern)
ALTER TABLE public.flash_presentations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own presentations" ON public.flash_presentations;
DROP POLICY IF EXISTS "Users can create presentations" ON public.flash_presentations;
DROP POLICY IF EXISTS "Users can update own presentations" ON public.flash_presentations;
DROP POLICY IF EXISTS "Users can delete own presentations" ON public.flash_presentations;
DROP POLICY IF EXISTS "Service role full access to presentations" ON public.flash_presentations;
DROP POLICY IF EXISTS "Presentations select policy" ON public.flash_presentations;
DROP POLICY IF EXISTS "Presentations insert policy" ON public.flash_presentations;
DROP POLICY IF EXISTS "Presentations update policy" ON public.flash_presentations;
DROP POLICY IF EXISTS "Presentations delete policy" ON public.flash_presentations;

CREATE POLICY "Presentations select policy"
    ON public.flash_presentations FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Presentations insert policy"
    ON public.flash_presentations FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Presentations update policy"
    ON public.flash_presentations FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Presentations delete policy"
    ON public.flash_presentations FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- SLIDES TABLE
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_slides (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    presentation_id UUID NOT NULL REFERENCES public.flash_presentations(id) ON DELETE CASCADE,
    
    -- Layout information
    layout_group TEXT NOT NULL,
    layout TEXT NOT NULL,
    index INTEGER NOT NULL,
    
    -- Slide content
    content JSONB NOT NULL,
    html_content TEXT,
    speaker_note TEXT,
    properties JSONB
);

-- Unique constraint to prevent duplicate slide positions
ALTER TABLE public.flash_slides
    DROP CONSTRAINT IF EXISTS flash_slides_unique_index;
ALTER TABLE public.flash_slides
    ADD CONSTRAINT flash_slides_unique_index
    UNIQUE (presentation_id, index);

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_slides_presentation 
    ON public.flash_slides(presentation_id);
CREATE INDEX IF NOT EXISTS idx_flash_slides_presentation_index 
    ON public.flash_slides(presentation_id, index);

-- RLS Policies (inherit ownership from presentation)
ALTER TABLE public.flash_slides ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view slides of own presentations" ON public.flash_slides;
DROP POLICY IF EXISTS "Users can insert slides for own presentations" ON public.flash_slides;
DROP POLICY IF EXISTS "Users can update slides of own presentations" ON public.flash_slides;
DROP POLICY IF EXISTS "Users can delete slides of own presentations" ON public.flash_slides;
DROP POLICY IF EXISTS "Service role full access to slides" ON public.flash_slides;
DROP POLICY IF EXISTS "Slides select policy" ON public.flash_slides;
DROP POLICY IF EXISTS "Slides insert policy" ON public.flash_slides;
DROP POLICY IF EXISTS "Slides update policy" ON public.flash_slides;
DROP POLICY IF EXISTS "Slides delete policy" ON public.flash_slides;

CREATE POLICY "Slides select policy"
    ON public.flash_slides FOR SELECT
    USING (
        (select public.get_user_role()) = 'service_role'
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_slides.presentation_id 
            AND p.user_id = (select public.get_user_id())
        )
    );

CREATE POLICY "Slides insert policy"
    ON public.flash_slides FOR INSERT
    WITH CHECK (
        (select public.get_user_role()) = 'service_role'
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_slides.presentation_id 
            AND p.user_id = (select public.get_user_id())
        )
    );

CREATE POLICY "Slides update policy"
    ON public.flash_slides FOR UPDATE
    USING (
        (select public.get_user_role()) = 'service_role'
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_slides.presentation_id 
            AND p.user_id = (select public.get_user_id())
        )
    );

CREATE POLICY "Slides delete policy"
    ON public.flash_slides FOR DELETE
    USING (
        (select public.get_user_role()) = 'service_role'
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_slides.presentation_id 
            AND p.user_id = (select public.get_user_id())
        )
    );

-- ============================================================================
-- ASSETS TABLE (unified image/icon storage)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_assets (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    presentation_id UUID REFERENCES public.flash_presentations(id) ON DELETE CASCADE,
    
    -- Asset scope (explicit ownership)
    asset_scope asset_scope_type NOT NULL DEFAULT 'presentation',
    
    -- Asset metadata
    asset_type TEXT DEFAULT 'image' CHECK (asset_type IN ('image', 'icon')),
    filename TEXT NOT NULL,
    storage_path TEXT NOT NULL, -- Supabase Storage path: bucket/folder/file
    
    -- Image dimensions
    width INTEGER,
    height INTEGER,
    
    -- File info
    mime_type TEXT NOT NULL,
    file_size INTEGER,
    
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Constraints to enforce asset_scope logic
ALTER TABLE public.flash_assets
    DROP CONSTRAINT IF EXISTS flash_assets_scope_check;
ALTER TABLE public.flash_assets
    ADD CONSTRAINT flash_assets_scope_check CHECK (
        (asset_scope = 'presentation' AND presentation_id IS NOT NULL) OR
        (asset_scope = 'user' AND user_id IS NOT NULL AND presentation_id IS NULL) OR
        (asset_scope = 'global' AND presentation_id IS NULL)
    );

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_assets_scope 
    ON public.flash_assets(asset_scope);
CREATE INDEX IF NOT EXISTS idx_flash_assets_presentation_id
    ON public.flash_assets(presentation_id);
CREATE INDEX IF NOT EXISTS idx_flash_assets_presentation_type 
    ON public.flash_assets(presentation_id, asset_type);
CREATE INDEX IF NOT EXISTS idx_flash_assets_user 
    ON public.flash_assets(user_id);
CREATE INDEX IF NOT EXISTS idx_flash_assets_storage_path 
    ON public.flash_assets(storage_path);

-- RLS Policies
ALTER TABLE public.flash_assets ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own assets" ON public.flash_assets;
DROP POLICY IF EXISTS "Users can create assets" ON public.flash_assets;
DROP POLICY IF EXISTS "Users can delete own assets" ON public.flash_assets;
DROP POLICY IF EXISTS "Service role full access to assets" ON public.flash_assets;
DROP POLICY IF EXISTS "Assets select policy" ON public.flash_assets;
DROP POLICY IF EXISTS "Assets insert policy" ON public.flash_assets;
DROP POLICY IF EXISTS "Assets delete policy" ON public.flash_assets;

CREATE POLICY "Assets select policy"
    ON public.flash_assets FOR SELECT
    USING (
        (select public.get_user_role()) = 'service_role'
        OR user_id = (select public.get_user_id())
        OR presentation_id IS NULL -- Global assets
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_assets.presentation_id 
            AND p.user_id = (select public.get_user_id())
        )
    );

CREATE POLICY "Assets insert policy"
    ON public.flash_assets FOR INSERT
    WITH CHECK (
        (select public.get_user_role()) = 'service_role'
        OR user_id = (select public.get_user_id())
        OR presentation_id IS NULL
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_assets.presentation_id 
            AND p.user_id = (select public.get_user_id())
        )
    );

CREATE POLICY "Assets delete policy"
    ON public.flash_assets FOR DELETE
    USING (
        (select public.get_user_role()) = 'service_role'
        OR user_id = (select public.get_user_id())
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_assets.presentation_id 
            AND p.user_id = (select public.get_user_id())
        )
    );

-- ============================================================================
-- PRESENTATION LAYOUT CODES TABLE (custom layouts)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_presentation_layout_codes (
    id SERIAL PRIMARY KEY,
    presentation_id UUID NOT NULL REFERENCES public.flash_presentations(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    -- Layout definition
    layout_id TEXT NOT NULL,
    layout_name TEXT NOT NULL,
    layout_code TEXT NOT NULL, -- TSX/React component code
    fonts JSONB, -- Array of font links
    
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_layout_codes_presentation 
    ON public.flash_presentation_layout_codes(presentation_id);
CREATE INDEX IF NOT EXISTS idx_flash_layout_codes_user 
    ON public.flash_presentation_layout_codes(user_id);

-- Trigger for updated_at
DROP TRIGGER IF EXISTS flash_layout_codes_updated_at ON public.flash_presentation_layout_codes;
CREATE TRIGGER flash_layout_codes_updated_at
    BEFORE UPDATE ON public.flash_presentation_layout_codes
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

-- RLS Policies
ALTER TABLE public.flash_presentation_layout_codes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own layout codes" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Users can create layout codes" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Users can update own layout codes" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Users can delete own layout codes" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Service role full access to layout codes" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Layout codes select policy" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Layout codes insert policy" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Layout codes update policy" ON public.flash_presentation_layout_codes;
DROP POLICY IF EXISTS "Layout codes delete policy" ON public.flash_presentation_layout_codes;

CREATE POLICY "Layout codes select policy"
    ON public.flash_presentation_layout_codes FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Layout codes insert policy"
    ON public.flash_presentation_layout_codes FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Layout codes update policy"
    ON public.flash_presentation_layout_codes FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Layout codes delete policy"
    ON public.flash_presentation_layout_codes FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- TEMPLATES TABLE
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_templates (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    name TEXT NOT NULL,
    description TEXT,
    is_public BOOLEAN DEFAULT FALSE, -- Allow sharing templates
    
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Unique constraint to prevent duplicate template names per user
ALTER TABLE public.flash_templates
    DROP CONSTRAINT IF EXISTS flash_templates_user_name_unique;
ALTER TABLE public.flash_templates
    ADD CONSTRAINT flash_templates_user_name_unique
    UNIQUE (user_id, name);

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_templates_user 
    ON public.flash_templates(user_id);
CREATE INDEX IF NOT EXISTS idx_flash_templates_public 
    ON public.flash_templates(is_public) WHERE is_public = TRUE;

-- RLS Policies
ALTER TABLE public.flash_templates ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own and public templates" ON public.flash_templates;
DROP POLICY IF EXISTS "Users can create templates" ON public.flash_templates;
DROP POLICY IF EXISTS "Users can update own templates" ON public.flash_templates;
DROP POLICY IF EXISTS "Users can delete own templates" ON public.flash_templates;
DROP POLICY IF EXISTS "Service role full access to templates" ON public.flash_templates;
DROP POLICY IF EXISTS "Templates select policy" ON public.flash_templates;
DROP POLICY IF EXISTS "Templates insert policy" ON public.flash_templates;
DROP POLICY IF EXISTS "Templates update policy" ON public.flash_templates;
DROP POLICY IF EXISTS "Templates delete policy" ON public.flash_templates;

CREATE POLICY "Templates select policy"
    ON public.flash_templates FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR is_public = TRUE
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Templates insert policy"
    ON public.flash_templates FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Templates update policy"
    ON public.flash_templates FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Templates delete policy"
    ON public.flash_templates FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- WEBHOOK SUBSCRIPTIONS TABLE
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_webhook_subscriptions (
    id TEXT PRIMARY KEY, -- 'webhook-{64-char-hex}'
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    url TEXT NOT NULL,
    secret TEXT,
    event TEXT NOT NULL,
    
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_webhooks_event 
    ON public.flash_webhook_subscriptions(event);
CREATE INDEX IF NOT EXISTS idx_flash_webhooks_user 
    ON public.flash_webhook_subscriptions(user_id);

-- RLS Policies
ALTER TABLE public.flash_webhook_subscriptions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own webhooks" ON public.flash_webhook_subscriptions;
DROP POLICY IF EXISTS "Users can create webhooks" ON public.flash_webhook_subscriptions;
DROP POLICY IF EXISTS "Users can delete own webhooks" ON public.flash_webhook_subscriptions;
DROP POLICY IF EXISTS "Service role full access to webhooks" ON public.flash_webhook_subscriptions;
DROP POLICY IF EXISTS "Webhooks select policy" ON public.flash_webhook_subscriptions;
DROP POLICY IF EXISTS "Webhooks insert policy" ON public.flash_webhook_subscriptions;
DROP POLICY IF EXISTS "Webhooks delete policy" ON public.flash_webhook_subscriptions;

CREATE POLICY "Webhooks select policy"
    ON public.flash_webhook_subscriptions FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Webhooks insert policy"
    ON public.flash_webhook_subscriptions FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Webhooks delete policy"
    ON public.flash_webhook_subscriptions FOR DELETE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- ASYNC PRESENTATION TASKS TABLE
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_async_presentation_tasks (
    id TEXT PRIMARY KEY, -- 'task-{64-char-hex}'
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    
    status task_status NOT NULL DEFAULT 'pending',
    message TEXT,
    error JSONB,
    data JSONB,
    
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_tasks_user 
    ON public.flash_async_presentation_tasks(user_id);
CREATE INDEX IF NOT EXISTS idx_flash_tasks_status 
    ON public.flash_async_presentation_tasks(user_id, status);
CREATE INDEX IF NOT EXISTS idx_flash_tasks_created 
    ON public.flash_async_presentation_tasks(created_at);

-- Trigger for updated_at
DROP TRIGGER IF EXISTS flash_tasks_updated_at ON public.flash_async_presentation_tasks;
CREATE TRIGGER flash_tasks_updated_at
    BEFORE UPDATE ON public.flash_async_presentation_tasks
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

-- RLS Policies
ALTER TABLE public.flash_async_presentation_tasks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own tasks" ON public.flash_async_presentation_tasks;
DROP POLICY IF EXISTS "Users can create tasks" ON public.flash_async_presentation_tasks;
DROP POLICY IF EXISTS "Users can update own tasks" ON public.flash_async_presentation_tasks;
DROP POLICY IF EXISTS "Service role full access to tasks" ON public.flash_async_presentation_tasks;
DROP POLICY IF EXISTS "Tasks select policy" ON public.flash_async_presentation_tasks;
DROP POLICY IF EXISTS "Tasks insert policy" ON public.flash_async_presentation_tasks;
DROP POLICY IF EXISTS "Tasks update policy" ON public.flash_async_presentation_tasks;

CREATE POLICY "Tasks select policy"
    ON public.flash_async_presentation_tasks FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Tasks insert policy"
    ON public.flash_async_presentation_tasks FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Tasks update policy"
    ON public.flash_async_presentation_tasks FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- KEY-VALUE STORE TABLE (user configuration)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_key_value (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    key TEXT NOT NULL,
    value JSONB NOT NULL,
    
    UNIQUE(user_id, key)
);

-- Indexes
CREATE INDEX IF NOT EXISTS idx_flash_kv_user_id
    ON public.flash_key_value(user_id);
CREATE INDEX IF NOT EXISTS idx_flash_kv_user_key 
    ON public.flash_key_value(user_id, key);

-- RLS Policies
ALTER TABLE public.flash_key_value ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can manage own key-value pairs" ON public.flash_key_value;
DROP POLICY IF EXISTS "Service role full access to key-value" ON public.flash_key_value;
DROP POLICY IF EXISTS "Key-value all policy" ON public.flash_key_value;

CREATE POLICY "Key-value all policy"
    ON public.flash_key_value FOR ALL
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- ============================================================================
-- ICONS TABLE (pgvector for semantic search)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.flash_icons (
    id SERIAL PRIMARY KEY,
    name TEXT UNIQUE NOT NULL,
    description TEXT NOT NULL,
    tags TEXT[],
    file_path TEXT NOT NULL, -- Path in Supabase Storage
    embedding vector(384), -- MiniLM_L6_V2 produces 384-dim vectors
    
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Vector similarity index (using ivfflat for cosine similarity)
CREATE INDEX IF NOT EXISTS idx_flash_icons_embedding 
    ON public.flash_icons 
    USING ivfflat (embedding vector_cosine_ops)
    WITH (lists = 100);

-- Text search index
CREATE INDEX IF NOT EXISTS idx_flash_icons_name 
    ON public.flash_icons USING gin(to_tsvector('english', name || ' ' || description));

-- RLS Policies (public read, service_role manages)
ALTER TABLE public.flash_icons ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read access for icons" ON public.flash_icons;
DROP POLICY IF EXISTS "Service role can manage icons" ON public.flash_icons;
DROP POLICY IF EXISTS "Icons select policy" ON public.flash_icons;
DROP POLICY IF EXISTS "Icons manage policy" ON public.flash_icons;
DROP POLICY IF EXISTS "Icons insert policy" ON public.flash_icons;
DROP POLICY IF EXISTS "Icons update policy" ON public.flash_icons;
DROP POLICY IF EXISTS "Icons delete policy" ON public.flash_icons;

-- Public SELECT — all roles can read icons
CREATE POLICY "Icons select policy"
    ON public.flash_icons FOR SELECT
    USING (TRUE);

-- Only service_role can INSERT/UPDATE/DELETE icons (separate per-action to avoid overlap with SELECT)
CREATE POLICY "Icons insert policy"
    ON public.flash_icons FOR INSERT
    WITH CHECK ((select public.get_user_role()) = 'service_role');

CREATE POLICY "Icons update policy"
    ON public.flash_icons FOR UPDATE
    USING ((select public.get_user_role()) = 'service_role');

CREATE POLICY "Icons delete policy"
    ON public.flash_icons FOR DELETE
    USING ((select public.get_user_role()) = 'service_role');

-- ============================================================================
-- HELPER FUNCTIONS FOR ICON SEARCH
-- ============================================================================

-- Vector similarity search function
CREATE OR REPLACE FUNCTION public.search_flash_icons_by_vector(
    query_embedding vector(384), 
    match_count int DEFAULT 5
)
RETURNS TABLE(
    name text, 
    file_path text, 
    similarity float
)
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $$
BEGIN
    RETURN QUERY
    SELECT 
        flash_icons.name, 
        flash_icons.file_path, 
        1 - (flash_icons.embedding <=> query_embedding) as similarity
    FROM public.flash_icons
    WHERE flash_icons.embedding IS NOT NULL
    ORDER BY flash_icons.embedding <=> query_embedding
    LIMIT match_count;
END;
$$;

-- Text-based icon search function
CREATE OR REPLACE FUNCTION public.search_flash_icons_by_text(
    query_text text,
    match_count int DEFAULT 10
)
RETURNS TABLE(
    name text,
    file_path text,
    rank float
)
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $$
BEGIN
    RETURN QUERY
    SELECT 
        flash_icons.name,
        flash_icons.file_path,
        ts_rank(
            to_tsvector('english', flash_icons.name || ' ' || flash_icons.description),
            plainto_tsquery('english', query_text)
        ) as rank
    FROM public.flash_icons
    WHERE to_tsvector('english', flash_icons.name || ' ' || flash_icons.description) 
        @@ plainto_tsquery('english', query_text)
    ORDER BY rank DESC
    LIMIT match_count;
END;
$$;

-- ============================================================================
-- STORAGE BUCKET POLICIES (Supabase Storage)
-- ============================================================================

-- Note: Storage bucket policies should be created via Supabase Dashboard or API
-- Buckets needed:
-- 1. flash-presentations (private) - Generated PPTX files
-- 2. flash-assets (public) - Images, icons
-- 3. flash-fonts (public) - Custom fonts

-- Example policy (run separately in Supabase Dashboard):
-- 
-- CREATE POLICY "Users can upload own assets"
-- ON storage.objects FOR INSERT
-- WITH CHECK (
--     bucket_id = 'flash-assets' AND
--     auth.uid()::text = (storage.foldername(name))[1]
-- );
--
-- CREATE POLICY "Public read access to assets"
-- ON storage.objects FOR SELECT
-- USING (bucket_id = 'flash-assets');

COMMIT;

-- ============================================================================
-- MIGRATIONS COMPLETE
-- ============================================================================
-- Next steps:
-- 1. Create Supabase Storage buckets: flash-presentations, flash-assets, flash-fonts
-- 2. Migrate icon embeddings from ChromaDB to pgvector
-- 3. Update backend code to use user authentication
-- 4. Migrate existing SQLite data to Supabase
-- ============================================================================

-- ============================================================================
-- Projects & Chats refactor — Pre-Phase A: workspace_project_id link (additive,
-- nullable, no FK; matches meridian convention). Idempotent; safe to re-run.
-- ============================================================================
BEGIN; 
SET LOCAL lock_timeout = '3s';  -- Pre-Phase A lock guard
ALTER TABLE public.flash_presentations ADD COLUMN IF NOT EXISTS workspace_project_id uuid;
CREATE INDEX IF NOT EXISTS idx_flash_presentations_workspace_project_id
  ON public.flash_presentations (workspace_project_id);
COMMIT;

-- ============================================================================
-- Projects & Chats refactor — Phase A: project_id link to new public.projects table
-- (additive, nullable, no FK; matches Pre-Phase A convention). Idempotent.
-- ============================================================================
BEGIN;  -- Phase A
SET LOCAL lock_timeout = '3s';  -- Phase A lock guard
ALTER TABLE public.flash_presentations ADD COLUMN IF NOT EXISTS project_id uuid;
CREATE INDEX IF NOT EXISTS idx_flash_presentations_project_id
  ON public.flash_presentations (project_id);
COMMIT;

-- ============================================================================
-- Presentation Version History — flash_presentation_versions (additive).
-- Each row is a full snapshot {"presentation": {...}, "slides": [...]} of the
-- editable state at the moment of a write. Append-only for users (no UPDATE
-- policy; DELETE is service_role-only for future pruning). Idempotent.
-- ============================================================================
BEGIN;
SET LOCAL lock_timeout = '3s';

CREATE TABLE IF NOT EXISTS public.flash_presentation_versions (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    presentation_id UUID NOT NULL REFERENCES public.flash_presentations(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    created_by UUID,
    version_number INTEGER NOT NULL,
    change_kind TEXT NOT NULL,
    change_summary TEXT,
    restored_from_version INTEGER,
    snapshot JSONB NOT NULL,
    snapshot_hash TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Coalescing support for deployments created before updated_at existed.
ALTER TABLE public.flash_presentation_versions
    ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW();

-- TEXT + CHECK (not enum) so this re-run migration can evolve allowed kinds
-- via DROP/ADD CONSTRAINT (ALTER TYPE ... ADD VALUE can't run in these blocks).
ALTER TABLE public.flash_presentation_versions
    DROP CONSTRAINT IF EXISTS flash_presentation_versions_kind_check;
ALTER TABLE public.flash_presentation_versions
    ADD CONSTRAINT flash_presentation_versions_kind_check
    CHECK (change_kind IN ('generate', 'update', 'edit_content', 'edit_global', 'restore', 'derive'));

ALTER TABLE public.flash_presentation_versions
    DROP CONSTRAINT IF EXISTS flash_presentation_versions_unique_number;
ALTER TABLE public.flash_presentation_versions
    ADD CONSTRAINT flash_presentation_versions_unique_number
    UNIQUE (presentation_id, version_number);

CREATE INDEX IF NOT EXISTS idx_flash_pres_versions_pres_num
    ON public.flash_presentation_versions(presentation_id, version_number DESC);
CREATE INDEX IF NOT EXISTS idx_flash_pres_versions_user
    ON public.flash_presentation_versions(user_id);

ALTER TABLE public.flash_presentation_versions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Presentation versions select policy" ON public.flash_presentation_versions;
DROP POLICY IF EXISTS "Presentation versions insert policy" ON public.flash_presentation_versions;
DROP POLICY IF EXISTS "Presentation versions update policy" ON public.flash_presentation_versions;
DROP POLICY IF EXISTS "Presentation versions delete policy" ON public.flash_presentation_versions;

CREATE POLICY "Presentation versions select policy"
    ON public.flash_presentation_versions FOR SELECT
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Presentation versions insert policy"
    ON public.flash_presentation_versions FOR INSERT
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

-- UPDATE is required by the 5-minute coalescing in
-- flash_create_presentation_version (SECURITY INVOKER), which folds rapid
-- successive edits into the head version instead of inserting a row each time.
CREATE POLICY "Presentation versions update policy"
    ON public.flash_presentation_versions FOR UPDATE
    USING (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    )
    WITH CHECK (
        (select public.get_user_id()) = user_id
        OR (select public.get_user_role()) = 'service_role'
    );

CREATE POLICY "Presentation versions delete policy"
    ON public.flash_presentation_versions FOR DELETE
    USING ((select public.get_user_role()) = 'service_role');

-- ============================================================================
-- Content-addressed slide storage (compaction).
-- Instead of re-storing every slide body in each version's full snapshot, each
-- unique slide body is stored ONCE in flash_slide_blobs keyed by a content
-- hash, and a version references an ordered TEXT[] of those hashes. The
-- {"presentation","slides"} snapshot is reconstructed on read
-- (flash_get_presentation_version), so the API contract is unchanged.
-- ============================================================================

-- Per-version pointers into the blob store. Slides are content-addressed in
-- flash_slide_blobs; the small presentation body is stored inline here. The
-- legacy `snapshot` column is dropped at the end of this file (phase 2); it is
-- referenced only behind column-existence guards so the migration re-runs safely
-- once it is gone.
ALTER TABLE public.flash_presentation_versions
    ADD COLUMN IF NOT EXISTS presentation_data JSONB,
    ADD COLUMN IF NOT EXISTS slide_hashes TEXT[];

-- Content-addressed slide bodies. Scoped per presentation so RLS is a simple
-- ownership check and blobs are reclaimed via ON DELETE CASCADE.
CREATE TABLE IF NOT EXISTS public.flash_slide_blobs (
    presentation_id UUID NOT NULL REFERENCES public.flash_presentations(id) ON DELETE CASCADE,
    content_hash TEXT NOT NULL,
    body JSONB NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (presentation_id, content_hash)
);

CREATE INDEX IF NOT EXISTS idx_flash_slide_blobs_pres
    ON public.flash_slide_blobs(presentation_id);

ALTER TABLE public.flash_slide_blobs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Slide blobs select policy" ON public.flash_slide_blobs;
DROP POLICY IF EXISTS "Slide blobs insert policy" ON public.flash_slide_blobs;
DROP POLICY IF EXISTS "Slide blobs delete policy" ON public.flash_slide_blobs;

CREATE POLICY "Slide blobs select policy"
    ON public.flash_slide_blobs FOR SELECT
    USING (
        (select public.get_user_role()) = 'service_role'
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_slide_blobs.presentation_id
              AND p.user_id = (select public.get_user_id())
        )
    );

CREATE POLICY "Slide blobs insert policy"
    ON public.flash_slide_blobs FOR INSERT
    WITH CHECK (
        (select public.get_user_role()) = 'service_role'
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_slide_blobs.presentation_id
              AND p.user_id = (select public.get_user_id())
        )
    );

CREATE POLICY "Slide blobs delete policy"
    ON public.flash_slide_blobs FOR DELETE
    USING (
        (select public.get_user_role()) = 'service_role'
        OR EXISTS (
            SELECT 1 FROM public.flash_presentations p
            WHERE p.id = flash_slide_blobs.presentation_id
              AND p.user_id = (select public.get_user_id())
        )
    );

-- Canonical content hash for a slide body. Strips the volatile id/presentation_id
-- (regenerated on every delete + bulk insert) so unchanged slides dedupe. jsonb
-- ::text is normalized (sorted keys), so this is reproducible across callers.
-- digest() lives in the extensions schema (functions run with search_path = '').
CREATE OR REPLACE FUNCTION public.flash_slide_content_hash(p_body JSONB)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
    SELECT encode(
        extensions.digest(((p_body - 'id') - 'presentation_id')::text, 'sha256'),
        'hex'
    );
$$;

-- Drop blob rows for a presentation no longer referenced by any of its versions
-- (e.g. after a session-coalescing fold replaces a head version's slide set).
CREATE OR REPLACE FUNCTION public.flash_gc_slide_blobs(p_presentation_id UUID)
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
    DELETE FROM public.flash_slide_blobs b
    WHERE b.presentation_id = p_presentation_id
      AND NOT EXISTS (
          SELECT 1 FROM public.flash_presentation_versions v
          WHERE v.presentation_id = p_presentation_id
            AND b.content_hash = ANY(v.slide_hashes)
      );
$$;

-- Race-tolerant version creation with head-hash dedupe (absorbs the editor's
-- 2s autosave loop) and Docs-style session coalescing: edits landing within
-- 5 minutes of the head version fold into it (head row updated in place,
-- updated_at refreshed) instead of inserting a row. A new version row is created
-- only when >= 5 minutes have passed since the head was created, or when either
-- side is a hard boundary kind (generate/restore/derive).
-- SECURITY INVOKER: RLS on both tables applies to caller.
-- Slides arrive as p_slides (a JSONB array) and are content-addressed into
-- flash_slide_blobs; the presentation body (p_presentation) is stored inline in
-- presentation_data. p_snapshot_hash (computed by the caller over the full
-- snapshot, volatile fields stripped) still drives head dedupe and coalescing.
CREATE OR REPLACE FUNCTION public.flash_create_presentation_version(
    p_presentation_id UUID,
    p_change_kind TEXT,
    p_presentation JSONB,
    p_slides JSONB,
    p_snapshot_hash TEXT,
    p_change_summary TEXT DEFAULT NULL,
    p_restored_from_version INTEGER DEFAULT NULL
)
RETURNS public.flash_presentation_versions
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    v_owner UUID;
    v_head public.flash_presentation_versions;
    v_row public.flash_presentation_versions;
    v_attempt INT := 0;
    v_slide_hashes TEXT[];
BEGIN
    SELECT p.user_id INTO v_owner
    FROM public.flash_presentations p
    WHERE p.id = p_presentation_id;
    IF v_owner IS NULL THEN
        RAISE EXCEPTION 'presentation not found';
    END IF;

    -- Serialize version creation per presentation: MAX+1 alone races under
    -- concurrent writers and exhausts the unique_violation retries. Lock is
    -- released at transaction end.
    PERFORM pg_advisory_xact_lock(hashtext('flash_pres_ver'), hashtext(p_presentation_id::text));

    SELECT * INTO v_head
    FROM public.flash_presentation_versions v
    WHERE v.presentation_id = p_presentation_id
    ORDER BY v.version_number DESC
    LIMIT 1;
    IF v_head.id IS NOT NULL
       AND v_head.snapshot_hash = p_snapshot_hash
       AND p_change_kind <> 'restore' THEN
        RETURN v_head;
    END IF;

    -- Content-address the slides: store each unique body once and build the
    -- ordered list of hashes this version points at.
    INSERT INTO public.flash_slide_blobs (presentation_id, content_hash, body)
    SELECT p_presentation_id, public.flash_slide_content_hash(e.slide), e.slide
    FROM jsonb_array_elements(COALESCE(p_slides, '[]'::jsonb)) AS e(slide)
    ON CONFLICT (presentation_id, content_hash) DO NOTHING;

    SELECT COALESCE(array_agg(public.flash_slide_content_hash(e.slide) ORDER BY e.ord), '{}')
    INTO v_slide_hashes
    FROM jsonb_array_elements(COALESCE(p_slides, '[]'::jsonb)) WITH ORDINALITY AS e(slide, ord);

    -- Session coalescing: fold this change into the head version when the
    -- head was created < 5 minutes ago and neither side is a boundary kind.
    -- created_at is deliberately NOT refreshed, so continuous editing still
    -- produces a new version every 5 minutes.
    IF v_head.id IS NOT NULL
       AND p_change_kind NOT IN ('generate', 'restore', 'derive')
       AND v_head.change_kind NOT IN ('generate', 'restore', 'derive')
       AND v_head.created_at > (NOW() - INTERVAL '5 minutes') THEN
        UPDATE public.flash_presentation_versions v
        SET presentation_data = p_presentation,
            slide_hashes = v_slide_hashes,
            snapshot_hash = p_snapshot_hash,
            change_kind = p_change_kind,
            change_summary = COALESCE(p_change_summary, v.change_summary),
            updated_at = NOW()
        WHERE v.id = v_head.id
        RETURNING * INTO v_row;
        PERFORM public.flash_gc_slide_blobs(p_presentation_id);
        RETURN v_row;
    END IF;

    LOOP
        v_attempt := v_attempt + 1;
        BEGIN
            INSERT INTO public.flash_presentation_versions (
                presentation_id, user_id, created_by, version_number,
                change_kind, change_summary, restored_from_version,
                presentation_data, slide_hashes, snapshot_hash
            )
            VALUES (
                p_presentation_id,
                v_owner,
                COALESCE((select public.get_user_id()), v_owner),
                COALESCE((
                    SELECT MAX(v.version_number)
                    FROM public.flash_presentation_versions v
                    WHERE v.presentation_id = p_presentation_id
                ), 0) + 1,
                p_change_kind, p_change_summary, p_restored_from_version,
                p_presentation, v_slide_hashes, p_snapshot_hash
            )
            RETURNING * INTO v_row;
            -- A fresh INSERT only adds blob references, so it cannot orphan a
            -- blob; GC runs only in the fold branch (which overwrites a head's
            -- slide_hashes).
            RETURN v_row;
        EXCEPTION WHEN unique_violation THEN
            IF v_attempt >= 3 THEN
                RAISE;
            END IF;
        END;
    END LOOP;
END;
$$;

-- Drop the prior signature (p_snapshot JSONB) so the changed parameter list
-- doesn't leave an orphaned overload that PostgREST could resolve ambiguously.
DROP FUNCTION IF EXISTS public.flash_create_presentation_version(UUID, TEXT, JSONB, TEXT, TEXT, INTEGER);

-- Reconstruct a version's full snapshot {"presentation","slides"} from its
-- content-addressed parts, so the API layer keeps reading version.snapshot.
-- SECURITY INVOKER: RLS on both tables applies to the caller.
CREATE OR REPLACE FUNCTION public.flash_get_presentation_version(
    p_presentation_id UUID,
    p_version_number INTEGER
)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
    SELECT (to_jsonb(v) - 'snapshot' - 'presentation_data' - 'slide_hashes')
        || jsonb_build_object(
        'snapshot', jsonb_build_object(
            'presentation', v.presentation_data,
            'slides', COALESCE((
                SELECT jsonb_agg(b.body ORDER BY h.ord)
                FROM unnest(v.slide_hashes) WITH ORDINALITY AS h(hash, ord)
                JOIN public.flash_slide_blobs b
                  ON b.presentation_id = v.presentation_id
                 AND b.content_hash = h.hash
            ), '[]'::jsonb)
        )
    )
    FROM public.flash_presentation_versions v
    WHERE v.presentation_id = p_presentation_id
      AND v.version_number = p_version_number;
$$;

-- One-time backfill of content-addressed storage from existing full snapshots.
-- Idempotent: only touches rows not yet migrated (slide_hashes IS NULL). Guarded
-- by a column-existence check so it is a no-op after phase 2 drops `snapshot`.
DO $$
DECLARE
    r RECORD;
BEGIN
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'flash_presentation_versions'
          AND column_name = 'snapshot'
    ) THEN
        FOR r IN
            SELECT id, presentation_id, snapshot
            FROM public.flash_presentation_versions
            WHERE slide_hashes IS NULL AND snapshot IS NOT NULL
        LOOP
            INSERT INTO public.flash_slide_blobs (presentation_id, content_hash, body)
            SELECT r.presentation_id, public.flash_slide_content_hash(e.slide), e.slide
            FROM jsonb_array_elements(COALESCE(r.snapshot->'slides', '[]'::jsonb)) AS e(slide)
            ON CONFLICT (presentation_id, content_hash) DO NOTHING;

            UPDATE public.flash_presentation_versions
            SET presentation_data = r.snapshot->'presentation',
                slide_hashes = COALESCE((
                    SELECT array_agg(public.flash_slide_content_hash(e.slide) ORDER BY e.ord)
                    FROM jsonb_array_elements(COALESCE(r.snapshot->'slides', '[]'::jsonb))
                        WITH ORDINALITY AS e(slide, ord)
                ), '{}')
            WHERE id = r.id;
        END LOOP;
    END IF;
END $$;

-- ============================================================================
-- Phase 2 — reclaim storage. Runs after the backfill has populated every row's
-- presentation_data + slide_hashes. Enforces the not-null invariant and drops
-- the now-redundant inline snapshot. Idempotent: SET NOT NULL is a no-op once
-- set, DROP COLUMN IF EXISTS a no-op once gone. The snapshot column is the
-- rollback/compare safety net, so this block ships only after phase 1 is
-- verified in prod (reconstruction confirmed lossless).
ALTER TABLE public.flash_presentation_versions
    ALTER COLUMN presentation_data SET NOT NULL,
    ALTER COLUMN slide_hashes SET NOT NULL;
ALTER TABLE public.flash_presentation_versions
    DROP COLUMN IF EXISTS snapshot;

COMMIT;
