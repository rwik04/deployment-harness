-- ============================================================================
-- JOB QUEUE SCHEMA FOR ASYNC AGENT TASKS
-- ============================================================================
-- Purpose: Async job scheduling for long-running agent tasks (>1 minute)
--          using PostgreSQL-based queue with pgcron for processing
-- ============================================================================

-- Enable required extensions
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "pg_cron";
CREATE EXTENSION IF NOT EXISTS "pg_net";

-- ============================================================================
-- JOB QUEUE TABLE
-- ============================================================================
-- Stores async jobs for both querier and deep_search agents
CREATE TABLE job_queue (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         uuid NOT NULL,
  agent_type      text NOT NULL CHECK (agent_type IN ('querier', 'deep_search')),
  conversation_id uuid,
  payload         jsonb NOT NULL,
  status          text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'completed', 'failed', 'cancelled')),
  priority        int DEFAULT 0,
  error_message   text,
  retry_count     int DEFAULT 0,
  max_retries     int DEFAULT 3,
  created_at      timestamptz DEFAULT now(),
  started_at      timestamptz,
  completed_at    timestamptz,
  expires_at      timestamptz DEFAULT (now() + interval '24 hours')
);

CREATE INDEX idx_job_queue_status ON job_queue(status) WHERE status IN ('pending', 'processing');
CREATE INDEX idx_job_queue_user_id ON job_queue(user_id);
CREATE INDEX idx_job_queue_agent_type ON job_queue(agent_type, status);
CREATE INDEX idx_job_queue_created_at ON job_queue(created_at DESC);
CREATE INDEX idx_job_queue_priority ON job_queue(priority DESC, created_at ASC) WHERE status = 'pending';
CREATE INDEX idx_job_queue_expires_at ON job_queue(expires_at) WHERE status IN ('pending', 'processing');

-- ============================================================================
-- NOTIFICATION QUEUE TABLE
-- ============================================================================
-- Stores pending notifications (email, push) to be sent
CREATE TABLE notification_queue (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  job_id          uuid REFERENCES job_queue(id) ON DELETE CASCADE,
  user_id         uuid NOT NULL,
  notification_type text NOT NULL CHECK (notification_type IN ('email', 'push', 'both')),
  recipient       text NOT NULL,
  subject         text,
  template        text,
  message         text NOT NULL,
  metadata        jsonb DEFAULT '{}'::jsonb,
  status          text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'failed', 'skipped')),
  retry_count     int DEFAULT 0,
  attempts        int DEFAULT 0,
  max_retries     int DEFAULT 3,
  error_message   text,
  last_error      text,
  scheduled_at    timestamptz DEFAULT now(),
  created_at      timestamptz DEFAULT now(),
  sent_at         timestamptz
);

CREATE INDEX idx_notification_queue_status ON notification_queue(status) WHERE status = 'pending';
CREATE INDEX idx_notification_queue_user_id ON notification_queue(user_id);
CREATE INDEX idx_notification_queue_job_id ON notification_queue(job_id);
CREATE INDEX idx_notification_queue_type ON notification_queue(notification_type, status);
-- Index to help schedule-based pending retrievals
CREATE INDEX idx_notification_queue_scheduled ON notification_queue(status, scheduled_at) WHERE status = 'pending';

-- ============================================================================
-- JOB PROCESSING FUNCTION
-- ============================================================================
-- Function to fetch and lock next pending job for processing
CREATE OR REPLACE FUNCTION get_next_pending_job()
RETURNS TABLE (
  job_id uuid,
  user_id uuid,
  agent_type text,
  conversation_id uuid,
  payload jsonb
) AS $$
BEGIN
  RETURN QUERY
  UPDATE job_queue
  SET 
    status = 'processing',
    started_at = now()
  WHERE id = (
    SELECT id
    FROM job_queue
    WHERE status = 'pending'
      AND (expires_at IS NULL OR expires_at > now())
    ORDER BY priority DESC, created_at ASC
    FOR UPDATE SKIP LOCKED
    LIMIT 1
  )
  RETURNING 
    job_queue.id,
    job_queue.user_id,
    job_queue.agent_type,
    job_queue.conversation_id,
    job_queue.payload;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- JOB COMPLETION FUNCTIONS
-- ============================================================================
-- Mark job as completed
CREATE OR REPLACE FUNCTION complete_job(
  p_job_id uuid,
  p_result jsonb DEFAULT NULL
)
RETURNS void AS $$
BEGIN
  UPDATE job_queue
  SET 
    status = 'completed',
    completed_at = now(),
    payload = CASE 
      WHEN p_result IS NOT NULL THEN payload || jsonb_build_object('result', p_result)
      ELSE payload
    END
  WHERE id = p_job_id;
END;
$$ LANGUAGE plpgsql;

-- Mark job as failed with retry logic
CREATE OR REPLACE FUNCTION fail_job(
  p_job_id uuid,
  p_error_message text
)
RETURNS void AS $$
DECLARE
  v_retry_count int;
  v_max_retries int;
BEGIN
  SELECT retry_count, max_retries
  INTO v_retry_count, v_max_retries
  FROM job_queue
  WHERE id = p_job_id;

  IF v_retry_count < v_max_retries THEN
    UPDATE job_queue
    SET 
      status = 'pending',
      retry_count = retry_count + 1,
      error_message = p_error_message,
      started_at = NULL
    WHERE id = p_job_id;
  ELSE
    UPDATE job_queue
    SET 
      status = 'failed',
      completed_at = now(),
      error_message = p_error_message
    WHERE id = p_job_id;
  END IF;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- CLEANUP FUNCTION
-- ============================================================================
-- Clean up expired and old completed jobs
CREATE OR REPLACE FUNCTION cleanup_old_jobs()
RETURNS void AS $$
BEGIN
  -- Delete expired pending jobs
  DELETE FROM job_queue
  WHERE status = 'pending'
    AND expires_at IS NOT NULL
    AND expires_at < now();

  -- Delete completed jobs older than 7 days
  DELETE FROM job_queue
  WHERE status IN ('completed', 'failed', 'cancelled')
    AND completed_at < now() - interval '7 days';

  -- Delete sent notifications older than 7 days
  DELETE FROM notification_queue
  WHERE status = 'sent'
    AND sent_at < now() - interval '7 days';
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- NOTIFICATION TRIGGER
-- ============================================================================
-- Automatically create notification when job completes
CREATE OR REPLACE FUNCTION create_job_completion_notification()
RETURNS TRIGGER AS $$
DECLARE
  v_user_email text;
  v_template text;
  v_subject text;
  v_message text;
BEGIN
  IF NEW.status = 'completed' AND OLD.status != 'completed' THEN
    v_template := NEW.agent_type || '.completed';
    v_subject := format('%s Task Completed', initcap(NEW.agent_type));
    v_message := format(
      'Your %s task has completed successfully.',
      NEW.agent_type
    );

    INSERT INTO notification_queue (
      job_id,
      user_id,
      recipient,
      notification_type,
      template,
      subject,
      message,
      metadata
    ) VALUES (
      NEW.id,
      NEW.user_id,
      NEW.user_id::text, -- Assuming user_id is email, but should be actual email
      'both',
      v_template,
      v_subject,
      v_message,
      jsonb_build_object(
        'job_id', NEW.id,
        'agent_type', NEW.agent_type,
        'conversation_id', NEW.conversation_id,
        'success', true
      )
    );
  ELSIF NEW.status = 'failed' AND OLD.status != 'failed' THEN
    v_template := NEW.agent_type || '.failed';
    v_subject := format('%s Task Failed', initcap(NEW.agent_type));
    v_message := format(
      'Your %s task has failed: %s',
      NEW.agent_type,
      COALESCE(NEW.error_message, 'Unknown error')
    );

    INSERT INTO notification_queue (
      job_id,
      user_id,
      recipient,
      notification_type,
      template,
      subject,
      message,
      metadata
    ) VALUES (
      NEW.id,
      NEW.user_id,
      NEW.user_id::text,
      'both',
      v_template,
      v_subject,
      v_message,
      jsonb_build_object(
        'job_id', NEW.id,
        'agent_type', NEW.agent_type,
        'error', NEW.error_message,
        'success', false
      )
    );
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER job_completion_notification
  AFTER UPDATE ON job_queue
  FOR EACH ROW
  WHEN (NEW.status IN ('completed', 'failed'))
  EXECUTE FUNCTION create_job_completion_notification();

-- ============================================================================
-- EDGE FUNCTION TRIGGER FOR NOTIFICATIONS
-- ============================================================================
-- Automatically call Edge Function when notification is inserted
CREATE OR REPLACE FUNCTION notify_edge_on_notification()
RETURNS trigger AS $$
BEGIN
  PERFORM net.http_post(
    url := 'https://<project>.functions.supabase.co/process-notification',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || current_setting('app.settings.service_role_key'),
      'Content-Type', 'application/json'
    ),
    body := jsonb_build_object(
      'notification_id', NEW.id
    )
  );
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trigger_process_notification
AFTER INSERT ON notification_queue
FOR EACH ROW
EXECUTE FUNCTION notify_edge_on_notification();

-- ============================================================================
-- ROW LEVEL SECURITY (RLS) POLICIES
-- ============================================================================
ALTER TABLE job_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE notification_queue ENABLE ROW LEVEL SECURITY;

-- Users can only access their own jobs
CREATE POLICY job_queue_isolation ON job_queue
  FOR ALL
  USING (user_id = auth.uid());

-- Users can only access their own notifications
CREATE POLICY notification_queue_isolation ON notification_queue
  FOR ALL
  USING (user_id = auth.uid());

-- ============================================================================
-- CRON JOBS SETUP
-- ============================================================================
-- Note: These need to be run by a superuser or in Supabase dashboard

-- Process jobs every minute (handled by external worker, not cron)
-- SELECT cron.schedule(
--   'cleanup-old-jobs',
--   '0 * * * *',  -- Every hour
--   'SELECT cleanup_old_jobs()'
-- );

-- ============================================================================
-- USEFUL QUERIES (COMMENTED FOR REFERENCE)
-- ============================================================================

-- Get user's job history:
-- SELECT id, agent_type, status, created_at, completed_at
-- FROM job_queue
-- WHERE user_id = $1
-- ORDER BY created_at DESC
-- LIMIT 50;

-- Get job status:
-- SELECT id, status, created_at, started_at, completed_at, error_message
-- FROM job_queue
-- WHERE id = $1 AND user_id = $2;

-- Cancel pending job:
-- UPDATE job_queue
-- SET status = 'cancelled', completed_at = now()
-- WHERE id = $1 AND user_id = $2 AND status = 'pending';

-- Get pending notifications:
-- SELECT * FROM notification_queue
-- WHERE status = 'pending'
-- ORDER BY created_at ASC
-- LIMIT 100;
