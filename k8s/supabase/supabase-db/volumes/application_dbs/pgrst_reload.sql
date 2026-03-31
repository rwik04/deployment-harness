-- Run last in the initdb migration chain (after app tables exist).
-- PostgREST may have connected while earlier files were still applying; its schema
-- cache would then miss tables (HTTP 404 on /rest/v1/<table>). NOTIFY forces a reload.
-- If no PostgREST listener exists yet, this is a no-op; app-migration-job also NOTIFYs.
NOTIFY pgrst, 'reload schema';
