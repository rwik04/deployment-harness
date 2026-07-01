-- ============================================================================
-- KNOWLEDGE / MEMORY SERVICE SCHEMA
-- ============================================================================
-- Source of truth for document/template/memory jobs. Qdrant, Memgraph, previews,
-- and generated files are derived artifacts and must be rebuildable from here.
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Reuse public.handle_updated_at() and auth helpers from earlier migrations.

DO $$ BEGIN
    CREATE TYPE knowledge_template_kind AS ENUM ('document', 'spreadsheet', 'presentation');
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

DO $$ BEGIN
    CREATE TYPE knowledge_template_status AS ENUM ('processing', 'completed', 'failed');
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

DO $$ BEGIN
    CREATE TYPE knowledge_job_status AS ENUM ('queued', 'running', 'succeeded', 'failed', 'canceled');
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

CREATE TABLE IF NOT EXISTS public.memory_sources (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    tenant_id UUID,
    project_id UUID,
    thread_id UUID,
    source_type TEXT NOT NULL,
    filename TEXT,
    content_type TEXT,
    storage_uri TEXT,
    source_hash TEXT,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_memory_sources_user_created
    ON public.memory_sources(user_id, created_at DESC)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_memory_sources_hash
    ON public.memory_sources(source_hash)
    WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS public.memory_source_blobs (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    filename TEXT NOT NULL,
    content_type TEXT NOT NULL,
    data BYTEA NOT NULL,
    source_hash TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_memory_source_blobs_user
    ON public.memory_source_blobs(user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.memory_events (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    tenant_id UUID,
    project_id UUID,
    thread_id UUID,
    event_type TEXT NOT NULL,
    source_type TEXT NOT NULL DEFAULT 'platform',
    memory_kind TEXT NOT NULL DEFAULT 'episodic',
    write_mode TEXT NOT NULL DEFAULT 'end_of_turn',
    importance INTEGER NOT NULL DEFAULT 3 CHECK (importance >= 0 AND importance <= 10),
    dedupe_key TEXT,
    valid_at TIMESTAMPTZ,
    expires_at TIMESTAMPTZ,
    status TEXT NOT NULL DEFAULT 'active',
    content TEXT NOT NULL DEFAULT '',
    source_refs JSONB NOT NULL DEFAULT '[]'::jsonb,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.memory_events
    ADD COLUMN IF NOT EXISTS memory_kind TEXT NOT NULL DEFAULT 'episodic';
ALTER TABLE public.memory_events
    ADD COLUMN IF NOT EXISTS write_mode TEXT NOT NULL DEFAULT 'end_of_turn';
ALTER TABLE public.memory_events
    ADD COLUMN IF NOT EXISTS importance INTEGER NOT NULL DEFAULT 3;
ALTER TABLE public.memory_events
    ADD COLUMN IF NOT EXISTS dedupe_key TEXT;
ALTER TABLE public.memory_events
    ADD COLUMN IF NOT EXISTS valid_at TIMESTAMPTZ;
ALTER TABLE public.memory_events
    ADD COLUMN IF NOT EXISTS expires_at TIMESTAMPTZ;
ALTER TABLE public.memory_events
    ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'active';

CREATE INDEX IF NOT EXISTS idx_memory_events_user_created
    ON public.memory_events(user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_memory_events_project_thread
    ON public.memory_events(user_id, project_id, thread_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_memory_events_type
    ON public.memory_events(user_id, event_type, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_memory_events_kind
    ON public.memory_events(user_id, memory_kind, created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS idx_memory_events_dedupe_key
    ON public.memory_events(user_id, dedupe_key)
    WHERE dedupe_key IS NOT NULL;

DROP TRIGGER IF EXISTS memory_sources_updated_at ON public.memory_sources;
CREATE TRIGGER memory_sources_updated_at
    BEFORE UPDATE ON public.memory_sources
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

CREATE TABLE IF NOT EXISTS public.knowledge_jobs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,
    status knowledge_job_status NOT NULL DEFAULT 'queued',
    phase TEXT NOT NULL DEFAULT 'queued',
    source_id UUID REFERENCES public.memory_sources(id) ON DELETE SET NULL,
    template_id UUID,
    workflow_id TEXT,
    error TEXT,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_knowledge_jobs_user_created
    ON public.knowledge_jobs(user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_knowledge_jobs_status
    ON public.knowledge_jobs(status, phase, created_at);
CREATE INDEX IF NOT EXISTS idx_knowledge_jobs_template
    ON public.knowledge_jobs(template_id);

DROP TRIGGER IF EXISTS knowledge_jobs_updated_at ON public.knowledge_jobs;
CREATE TRIGGER knowledge_jobs_updated_at
    BEFORE UPDATE ON public.knowledge_jobs
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

CREATE TABLE IF NOT EXISTS public.normalized_artifacts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    source_id UUID REFERENCES public.memory_sources(id) ON DELETE CASCADE,
    parser_used TEXT NOT NULL,
    parser_version TEXT,
    artifact_version TEXT NOT NULL DEFAULT 'finaiance.normalized.v1',
    full_text TEXT,
    blocks JSONB NOT NULL DEFAULT '[]'::jsonb,
    outline JSONB NOT NULL DEFAULT '[]'::jsonb,
    layout JSONB NOT NULL DEFAULT '{}'::jsonb,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_normalized_artifacts_source
    ON public.normalized_artifacts(source_id)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_normalized_artifacts_user_created
    ON public.normalized_artifacts(user_id, created_at DESC)
    WHERE deleted_at IS NULL;

DROP TRIGGER IF EXISTS normalized_artifacts_updated_at ON public.normalized_artifacts;
CREATE TRIGGER normalized_artifacts_updated_at
    BEFORE UPDATE ON public.normalized_artifacts
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

CREATE TABLE IF NOT EXISTS public.document_outlines (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    source_id UUID REFERENCES public.memory_sources(id) ON DELETE CASCADE,
    artifact_id UUID REFERENCES public.normalized_artifacts(id) ON DELETE CASCADE,
    native_outline JSONB NOT NULL DEFAULT '[]'::jsonb,
    parser_outline JSONB NOT NULL DEFAULT '[]'::jsonb,
    semantic_outline JSONB NOT NULL DEFAULT '[]'::jsonb,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_document_outlines_source
    ON public.document_outlines(source_id)
    WHERE deleted_at IS NULL;

DROP TRIGGER IF EXISTS document_outlines_updated_at ON public.document_outlines;
CREATE TRIGGER document_outlines_updated_at
    BEFORE UPDATE ON public.document_outlines
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

CREATE TABLE IF NOT EXISTS public.document_outline_nodes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    outline_id UUID NOT NULL REFERENCES public.document_outlines(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    parent_id UUID,
    level INTEGER NOT NULL DEFAULT 1,
    title TEXT NOT NULL,
    summary TEXT,
    kind TEXT NOT NULL DEFAULT 'section',
    page_start INTEGER,
    page_end INTEGER,
    slide_start INTEGER,
    slide_end INTEGER,
    source_spans JSONB NOT NULL DEFAULT '[]'::jsonb,
    retrieval_unit_ids JSONB NOT NULL DEFAULT '[]'::jsonb,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_document_outline_nodes_outline
    ON public.document_outline_nodes(outline_id, level);
CREATE INDEX IF NOT EXISTS idx_document_outline_nodes_user_title
    ON public.document_outline_nodes USING gin(to_tsvector('english', COALESCE(title, '')));

CREATE TABLE IF NOT EXISTS public.retrieval_units (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    tenant_id UUID,
    project_id UUID,
    thread_id UUID,
    source_id UUID REFERENCES public.memory_sources(id) ON DELETE CASCADE,
    artifact_id UUID REFERENCES public.normalized_artifacts(id) ON DELETE SET NULL,
    -- Outline ids currently come from normalized artifact JSON. They remain
    -- stable source refs for Qdrant/Memgraph even before outline rows are
    -- materialized in document_outline_nodes.
    outline_node_id UUID,
    unit_type TEXT NOT NULL,
    text TEXT NOT NULL,
    qdrant_point_id TEXT,
    lexical_tsv tsvector GENERATED ALWAYS AS (to_tsvector('english', COALESCE(text, ''))) STORED,
    source_refs JSONB NOT NULL DEFAULT '[]'::jsonb,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_retrieval_units_user_created
    ON public.retrieval_units(user_id, created_at DESC)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_retrieval_units_lexical
    ON public.retrieval_units USING gin(lexical_tsv);
CREATE INDEX IF NOT EXISTS idx_retrieval_units_source
    ON public.retrieval_units(source_id)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_retrieval_units_scope
    ON public.retrieval_units(user_id, project_id, thread_id, updated_at DESC)
    WHERE deleted_at IS NULL;

DROP TRIGGER IF EXISTS retrieval_units_updated_at ON public.retrieval_units;
CREATE TRIGGER retrieval_units_updated_at
    BEFORE UPDATE ON public.retrieval_units
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

ALTER TABLE public.retrieval_units
    DROP CONSTRAINT IF EXISTS retrieval_units_outline_node_id_fkey;

-- `public.templates` is the canonical template registry for documents,
-- spreadsheets, and presentations. It is created by 02-files.sql; Knowledge
-- enriches it with soft-delete support and can point file ids at either
-- user_files or memory_source_blobs while generated artifacts are still DB
-- backed.
ALTER TABLE public.templates
    ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;
ALTER TABLE public.templates
    DROP CONSTRAINT IF EXISTS templates_source_file_id_fkey;
ALTER TABLE public.templates
    DROP CONSTRAINT IF EXISTS templates_template_file_id_fkey;

CREATE INDEX IF NOT EXISTS idx_templates_user_updated_active
    ON public.templates(user_id, updated_at DESC)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_templates_kind_active
    ON public.templates(user_id, kind, updated_at DESC)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_templates_search_active
    ON public.templates USING gin(to_tsvector('english', COALESCE(name, '') || ' ' || COALESCE(description, '')))
    WHERE deleted_at IS NULL;

DO $$
BEGIN
    IF to_regclass('public.knowledge_templates') IS NOT NULL THEN
        INSERT INTO public.templates (
            id, user_id, name, description, kind, status, source_file_id,
            template_file_id, source_ingestion_id, source_hash, template_schema,
            fields, preview_markdown, metadata, error, created_at, updated_at,
            deleted_at
        )
        SELECT
            id, user_id, name, description, kind::text, status::text,
            source_file_id, template_file_id, source_ingestion_id, source_hash,
            template_schema, fields, preview_markdown, metadata, error,
            created_at, updated_at, deleted_at
        FROM public.knowledge_templates
        ON CONFLICT (id) DO UPDATE SET
            name = EXCLUDED.name,
            description = EXCLUDED.description,
            kind = EXCLUDED.kind,
            status = EXCLUDED.status,
            source_file_id = EXCLUDED.source_file_id,
            template_file_id = EXCLUDED.template_file_id,
            source_ingestion_id = EXCLUDED.source_ingestion_id,
            source_hash = EXCLUDED.source_hash,
            template_schema = EXCLUDED.template_schema,
            fields = EXCLUDED.fields,
            preview_markdown = EXCLUDED.preview_markdown,
            metadata = EXCLUDED.metadata,
            error = EXCLUDED.error,
            updated_at = EXCLUDED.updated_at,
            deleted_at = EXCLUDED.deleted_at;
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.wiki_pages (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    tenant_id UUID,
    project_id UUID,
    thread_id UUID,
    path TEXT NOT NULL,
    scope TEXT NOT NULL DEFAULT 'user',
    title TEXT NOT NULL,
    content TEXT NOT NULL,
    source_refs JSONB NOT NULL DEFAULT '[]'::jsonb,
    graph_refs JSONB NOT NULL DEFAULT '[]'::jsonb,
    chunk_refs JSONB NOT NULL DEFAULT '[]'::jsonb,
    confidence NUMERIC NOT NULL DEFAULT 1.0,
    status TEXT NOT NULL DEFAULT 'active',
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at TIMESTAMPTZ
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_wiki_pages_user_path_active
    ON public.wiki_pages(user_id, path)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_wiki_pages_scope_updated
    ON public.wiki_pages(user_id, scope, updated_at DESC)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_wiki_pages_search
    ON public.wiki_pages USING gin(to_tsvector('english', COALESCE(title, '') || ' ' || COALESCE(content, '')))
    WHERE deleted_at IS NULL;

DROP TRIGGER IF EXISTS wiki_pages_updated_at ON public.wiki_pages;
CREATE TRIGGER wiki_pages_updated_at
    BEFORE UPDATE ON public.wiki_pages
    FOR EACH ROW
    EXECUTE FUNCTION public.handle_updated_at();

CREATE TABLE IF NOT EXISTS public.context_assemblies (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    tenant_id UUID,
    thread_id UUID,
    project_id UUID,
    query TEXT NOT NULL,
    context_pack JSONB NOT NULL DEFAULT '[]'::jsonb,
    citations JSONB NOT NULL DEFAULT '[]'::jsonb,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_context_assemblies_user_created
    ON public.context_assemblies(user_id, created_at DESC);

-- ============================================================================
-- RLS
-- ============================================================================

ALTER TABLE public.memory_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.memory_source_blobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.memory_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.knowledge_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.normalized_artifacts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.document_outlines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.document_outline_nodes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.retrieval_units ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wiki_pages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.context_assemblies ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.knowledge_owner_or_service(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
AS $$
    SELECT (select public.get_user_id()) = p_user_id
        OR (select public.get_user_role()) = 'service_role';
$$;

DO $$
DECLARE
    table_name text;
BEGIN
    FOREACH table_name IN ARRAY ARRAY[
        'memory_sources',
        'memory_source_blobs',
        'memory_events',
        'knowledge_jobs',
        'normalized_artifacts',
        'document_outlines',
        'document_outline_nodes',
        'retrieval_units',
        'templates',
        'wiki_pages',
        'context_assemblies'
    ]
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS "%s select policy" ON public.%I', table_name, table_name);
        EXECUTE format('DROP POLICY IF EXISTS "%s insert policy" ON public.%I', table_name, table_name);
        EXECUTE format('DROP POLICY IF EXISTS "%s update policy" ON public.%I', table_name, table_name);
        EXECUTE format('DROP POLICY IF EXISTS "%s delete policy" ON public.%I', table_name, table_name);

        EXECUTE format('CREATE POLICY "%s select policy" ON public.%I FOR SELECT USING (public.knowledge_owner_or_service(user_id))', table_name, table_name);
        EXECUTE format('CREATE POLICY "%s insert policy" ON public.%I FOR INSERT WITH CHECK (public.knowledge_owner_or_service(user_id))', table_name, table_name);
        EXECUTE format('CREATE POLICY "%s update policy" ON public.%I FOR UPDATE USING (public.knowledge_owner_or_service(user_id)) WITH CHECK (public.knowledge_owner_or_service(user_id))', table_name, table_name);
        EXECUTE format('CREATE POLICY "%s delete policy" ON public.%I FOR DELETE USING (public.knowledge_owner_or_service(user_id))', table_name, table_name);
    END LOOP;
END $$;

COMMIT;
