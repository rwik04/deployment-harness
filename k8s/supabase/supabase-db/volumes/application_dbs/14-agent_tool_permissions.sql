-- ============================================================================
-- AGENT TOOL PERMISSIONS — PRODUCTION DATABASE SCHEMA
-- Target: Supabase / PostgreSQL
-- Safe to run from scratch
-- ============================================================================
-- Tracks how autonomously the agent is allowed to use each tool.
--
--   agent_tool_connectors   — admin-managed: groups of related tools (Gmail, OneDrive, …)
--   agent_tools             — admin-managed: one row per tool; owns description + default
--   agent_tool_permissions  — per-user "answers"; absence of a row means use the tool's
--                             default_permission from agent_tools.
-- ============================================================================

BEGIN;

-- ============================================================================
-- EXTENSIONS
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ============================================================================
-- 1. CATALOG: CONNECTORS
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.agent_tool_connectors (
  id           text PRIMARY KEY,                            -- e.g. "gmail"
  name         text NOT NULL,                                -- e.g. "Gmail"
  caption      text NOT NULL,                                -- shown under the name in the UI
  icon         text NOT NULL,                                -- string hint → Lucide icon on the frontend
  sort_order   int  NOT NULL DEFAULT 0,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);

-- ============================================================================
-- 2. CATALOG: TOOLS
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.agent_tools (
  id                  text PRIMARY KEY,                     -- e.g. "gmail.send_email" — FK target for permissions
  connector_id        text NOT NULL REFERENCES public.agent_tool_connectors(id) ON DELETE CASCADE,
  name                text NOT NULL,                         -- function-style name shown in UI ("send_email")
  category            text NOT NULL CHECK (category IN ('read','write','destructive')),
  description         text NOT NULL,                         -- tool's purpose; used by future LLM/agent integration
  default_permission  text NOT NULL CHECK (default_permission IN ('auto','approval','disabled')),
  sort_order          int  NOT NULL DEFAULT 0,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_agent_tools_connector ON public.agent_tools(connector_id);

-- ============================================================================
-- 3. USER ANSWERS
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.agent_tool_permissions (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tool_key     text NOT NULL REFERENCES public.agent_tools(id) ON DELETE CASCADE,
  permission   text NOT NULL CHECK (permission IN ('auto','approval','disabled')),
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, tool_key)
);

CREATE INDEX IF NOT EXISTS idx_atp_user_id   ON public.agent_tool_permissions(user_id);
CREATE INDEX IF NOT EXISTS idx_atp_user_tool ON public.agent_tool_permissions(user_id, tool_key);

-- ============================================================================
-- 4. UPDATED_AT TRIGGERS (per-table function, matches the convention used by
--    02-files.sql)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.handle_agent_tool_connectors_update_timestamp()
RETURNS trigger
SECURITY DEFINER
SET search_path = ''
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.handle_agent_tools_update_timestamp()
RETURNS trigger
SECURITY DEFINER
SET search_path = ''
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.handle_agent_tool_permissions_update_timestamp()
RETURNS trigger
SECURITY DEFINER
SET search_path = ''
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_agent_tool_connectors_updated_timestamp ON public.agent_tool_connectors;
CREATE TRIGGER on_agent_tool_connectors_updated_timestamp
  BEFORE UPDATE ON public.agent_tool_connectors
  FOR EACH ROW EXECUTE FUNCTION public.handle_agent_tool_connectors_update_timestamp();

DROP TRIGGER IF EXISTS on_agent_tools_updated_timestamp ON public.agent_tools;
CREATE TRIGGER on_agent_tools_updated_timestamp
  BEFORE UPDATE ON public.agent_tools
  FOR EACH ROW EXECUTE FUNCTION public.handle_agent_tools_update_timestamp();

DROP TRIGGER IF EXISTS on_agent_tool_permissions_updated_timestamp ON public.agent_tool_permissions;
CREATE TRIGGER on_agent_tool_permissions_updated_timestamp
  BEFORE UPDATE ON public.agent_tool_permissions
  FOR EACH ROW EXECUTE FUNCTION public.handle_agent_tool_permissions_update_timestamp();

-- ============================================================================
-- 5. ROW-LEVEL SECURITY
-- ============================================================================

-- Catalog: readable by any signed-in user; writes happen via the backend's service role.
ALTER TABLE public.agent_tool_connectors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agent_tools           ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS atc_read_authenticated ON public.agent_tool_connectors;
CREATE POLICY atc_read_authenticated ON public.agent_tool_connectors
  FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS ats_read_authenticated ON public.agent_tools;
CREATE POLICY ats_read_authenticated ON public.agent_tools
  FOR SELECT TO authenticated USING (true);

-- User answers: each user sees / mutates only their own rows.
ALTER TABLE public.agent_tool_permissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS atp_select_own ON public.agent_tool_permissions;
CREATE POLICY atp_select_own ON public.agent_tool_permissions
  FOR SELECT USING (auth.uid() = user_id);

DROP POLICY IF EXISTS atp_insert_own ON public.agent_tool_permissions;
CREATE POLICY atp_insert_own ON public.agent_tool_permissions
  FOR INSERT WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS atp_update_own ON public.agent_tool_permissions;
CREATE POLICY atp_update_own ON public.agent_tool_permissions
  FOR UPDATE USING (auth.uid() = user_id);

DROP POLICY IF EXISTS atp_delete_own ON public.agent_tool_permissions;
CREATE POLICY atp_delete_own ON public.agent_tool_permissions
  FOR DELETE USING (auth.uid() = user_id);

-- ============================================================================
-- 6. SEED: CONNECTORS
-- ============================================================================

INSERT INTO public.agent_tool_connectors (id, name, caption, icon, sort_order) VALUES
  ('google-calendar',    'Google Calendar',  'Read calendars, schedule events.',     'calendar',    10),
  ('gmail',              'Gmail',            'Read threads and send mail.',          'inbox',       20),
  ('google-drive',       'Google Drive',     'Browse, search and download files.',   'hard-drive',  23),
  ('google-sheets',      'Google Sheets',    'Read and append spreadsheet data.',    'table',       26),
  ('google-docs',        'Google Docs',      'Read and create documents.',           'file-text',   28),
  ('onedrive',           'OneDrive',         'Browse and update files.',             'hard-drive',  30),
  ('microsoft-calendar', 'Outlook Calendar', 'Read calendars, create events.',       'calendar',    40),
  ('outlook-mail',       'Outlook Mail',     'Read inbox, send mail.',               'inbox',       50),
  ('contacts',           'Microsoft Contacts', 'Read and create contacts.',          'users-round',    60),
  ('teams',              'Microsoft Teams',  'Read personal chats, send messages.',  'users',          70),
  ('slack',              'Slack',            'Read channels, post messages.',        'message-square', 80),
  ('quickbooks',         'QuickBooks',       'Read company books and reports.',      'file-spreadsheet', 90),
  ('tally',              'Tally',            'Read ledgers & reports; create ledgers.', 'book-open',    100)
ON CONFLICT (id) DO UPDATE SET
  name       = EXCLUDED.name,
  caption    = EXCLUDED.caption,
  icon       = EXCLUDED.icon,
  sort_order = EXCLUDED.sort_order;

-- ============================================================================
-- 7. SEED: TOOLS
-- ============================================================================

INSERT INTO public.agent_tools (id, connector_id, name, category, description, default_permission, sort_order) VALUES
  ('gcal.list_events',         'google-calendar',    'list_events',         'read',        'List Google Calendar events within an optional date range.',                'auto',     10),
  ('gcal.get_event',           'google-calendar',    'get_event',           'read',        'Fetch a single Google Calendar event by id.',                              'auto',     20),
  ('gcal.update_event',        'google-calendar',    'update_event',        'write',       'Update an existing Google Calendar event.',                                'approval', 40),
  ('gcal.delete_event',        'google-calendar',    'delete_event',        'destructive', 'Permanently delete a Google Calendar event.',                              'disabled', 50),

  ('gmail.list_messages',      'gmail',              'list_messages',       'read',        'List Gmail messages or threads, optionally filtered by query or label.',   'auto',     10),
  ('gmail.get_message',        'gmail',              'get_message',         'read',        'Fetch the full contents of a single Gmail message.',                       'auto',     20),
  ('gmail.send_message',       'gmail',              'send_message',        'write',       'Compose and send an email on the user''s behalf.',                         'approval', 30),

  ('gdrive.list_files',        'google-drive',       'list_files',          'read',        'List files and folders in Google Drive, optionally scoped to a folder.',   'auto',     10),
  ('gdrive.search_files',      'google-drive',       'search_files',        'read',        'Full-text search across Google Drive items.',                              'auto',     20),
  ('gdrive.get_file_metadata', 'google-drive',       'get_file_metadata',   'read',        'Fetch metadata for a single Google Drive file by id.',                     'auto',     30),
  ('gdrive.download_file',     'google-drive',       'download_file',       'read',        'Download the raw contents of a Google Drive file.',                        'auto',     40),
  ('gdrive.create_folder',     'google-drive',       'create_folder',       'write',       'Create a new folder in Google Drive.',                                     'approval', 50),
  ('gdrive.create_file',       'google-drive',       'create_file',         'write',       'Create a new file in Google Drive.',                                       'approval', 60),

  ('gsheets.get_spreadsheet',  'google-sheets',      'get_spreadsheet',     'read',        'Fetch a Google Sheets spreadsheet''s metadata and sheet list.',            'auto',     10),
  ('gsheets.get_values',       'google-sheets',      'get_values',          'read',        'Read cell values from a range in a Google Sheets spreadsheet.',            'auto',     20),
  ('gsheets.append_values',    'google-sheets',      'append_values',       'write',       'Append rows of values to a Google Sheets spreadsheet.',                    'approval', 30),

  ('gdocs.list_documents',     'google-docs',        'list_documents',      'read',        'List Google Docs documents, optionally scoped to a folder.',               'auto',     10),
  ('gdocs.get_document',       'google-docs',        'get_document',        'read',        'Fetch the contents of a single Google Docs document by id.',               'auto',     20),
  ('gdocs.create_document',    'google-docs',        'create_document',     'write',       'Create a new Google Docs document.',                                       'approval', 30),

  ('onedrive.list_files',      'onedrive',           'list_files',          'read',        'List files and folders in OneDrive, optionally scoped to a folder.',       'auto',     10),
  ('onedrive.search_files',    'onedrive',           'search_files',        'read',        'Full-text search across OneDrive items.',                                  'auto',     20),
  ('onedrive.download_file',   'onedrive',           'download_file',       'read',        'Download the raw contents of a OneDrive file.',                            'auto',     30),
  ('onedrive.create_folder',   'onedrive',           'create_folder',       'write',       'Create a new folder in OneDrive.',                                         'approval', 40),
  ('onedrive.create_file',     'onedrive',           'create_file',         'write',       'Create a new file in OneDrive.',                                           'approval', 50),

  ('mscal.list_events',        'microsoft-calendar', 'list_events',         'read',        'List Microsoft Calendar events, optionally within a date range.',          'auto',     10),
  ('mscal.get_event',          'microsoft-calendar', 'get_event',           'read',        'Fetch a single Microsoft Calendar event by id.',                           'auto',     20),
  ('mscal.update_event',       'microsoft-calendar', 'update_event',        'write',       'Update an existing Microsoft Calendar event.',                             'approval', 40),
  ('mscal.delete_event',       'microsoft-calendar', 'delete_event',        'destructive', 'Permanently delete a Microsoft Calendar event.',                           'disabled', 50),

  ('msmail.list_messages',     'outlook-mail',       'list_messages',       'read',        'List Outlook messages from the inbox or a named folder.',                  'auto',     10),
  ('msmail.get_message',       'outlook-mail',       'get_message',         'read',        'Fetch the full contents of a single Outlook message.',                     'auto',     20),
  ('msmail.send_message',      'outlook-mail',       'send_message',        'write',       'Send an email through the user''s Outlook mailbox.',                       'approval', 30),

  ('contacts.list_contacts',   'contacts',           'list_contacts',       'read',        'List the user''s address-book contacts.',                                  'auto',     10),
  ('contacts.get_contact',     'contacts',           'get_contact',         'read',        'Fetch a single contact by id.',                                            'auto',     20),
  ('contacts.create_contact',  'contacts',           'create_contact',      'write',       'Create a new contact in the address book.',                                'approval', 30),

  ('teams.list_chats',         'teams',              'list_chats',          'read',        'List the user''s Microsoft Teams chats.',                                  'auto',     10),
  ('teams.get_chat',           'teams',              'get_chat',            'read',        'Fetch a single Teams chat by id.',                                         'auto',     20),
  ('teams.list_chat_messages', 'teams',              'list_chat_messages',  'read',        'List messages in a Teams chat.',                                           'auto',     30),
  ('teams.get_chat_message',   'teams',              'get_chat_message',    'read',        'Fetch a single message from a Teams chat.',                                'auto',     40),
  ('teams.send_chat_message',  'teams',              'send_chat_message',   'write',       'Send a message to a Teams chat.',                                          'approval', 50),

  ('slack.list_channels',         'slack', 'list_channels',         'read',  'List public channels in the connected Slack workspace.',                                 'auto',     10),
  ('slack.list_channel_messages', 'slack', 'list_channel_messages', 'read',  'Read past messages in a public Slack channel (requires channels:history).',              'auto',     20),
  ('slack.list_users',            'slack', 'list_users',            'read',  'List members of the Slack workspace.',                                                   'auto',     30),
  ('slack.get_user',              'slack', 'get_user',              'read',  'Fetch a Slack user''s profile (including email when users:read.email was granted).',     'auto',     40),
  ('slack.send_message',          'slack', 'send_message',          'write', 'Post a message to a Slack channel or DM as the FinAIance bot.',                          'approval', 50),
  ('slack.open_conversation',     'slack', 'open_conversation',     'read',  'Find or open a direct-message channel with one or more users (conversations.open).',      'auto',     45),
  ('slack.upload_file',           'slack', 'upload_file',           'write', 'Upload a file into a Slack channel or DM the bot can access.',                           'approval', 60),

  ('quickbooks.get_company_info',       'quickbooks', 'get_company_info',       'read', 'Fetch the connected QuickBooks company profile (name, legal name, address, currency).',                       'auto', 10),
  ('quickbooks.list_accounts',          'quickbooks', 'list_accounts',          'read', 'List the QuickBooks chart of accounts.',                                                                         'auto', 20),
  ('quickbooks.list_customers',         'quickbooks', 'list_customers',         'read', 'List customers from the connected QuickBooks company.',                                                          'auto', 30),
  ('quickbooks.list_invoices',          'quickbooks', 'list_invoices',          'read', 'List QuickBooks invoices, optionally filtered by date range or customer.',                                       'auto', 40),
  ('quickbooks.get_profit_and_loss',    'quickbooks', 'get_profit_and_loss',    'read', 'Fetch the Profit & Loss report for the connected QuickBooks company.',                                           'auto', 50),
  ('quickbooks.get_charge',             'quickbooks', 'get_charge',             'read', 'Retrieve a QuickBooks Payments charge by id (requires the com.intuit.quickbooks.payment scope at connect time).', 'auto', 60),
  ('quickbooks.get_balance_sheet',      'quickbooks', 'get_balance_sheet',      'read', 'Fetch the Balance Sheet report for the connected QuickBooks company.',                    'auto', 70),
  ('quickbooks.get_cash_flow',          'quickbooks', 'get_cash_flow',          'read', 'Fetch the Statement of Cash Flows for the connected QuickBooks company.',                 'auto', 80),
  ('quickbooks.get_trial_balance',      'quickbooks', 'get_trial_balance',      'read', 'Fetch the Trial Balance report for the connected QuickBooks company.',                    'auto', 90),
  ('quickbooks.get_report',             'quickbooks', 'get_report',             'read', 'Run any QuickBooks report by name (General Ledger, AR/AP aging, customer/vendor balance, sales, transaction list, …).', 'auto', 100),
  ('quickbooks.list_entities',          'quickbooks', 'list_entities',          'read', 'List any QuickBooks entity: vendors, items, bills, payments, estimates, journal entries, purchases, employees, and more.', 'auto', 110),
  ('quickbooks.create_or_update_entity','quickbooks', 'create_or_update_entity','write','Create or update a QuickBooks entity (invoice, customer, vendor, bill, item, payment, journal entry, …) — writes to the books.', 'approval', 120),
  ('quickbooks.send_invoice',           'quickbooks', 'send_invoice',           'write','Email a QuickBooks invoice to the customer.',                                             'approval', 130),
  ('quickbooks.create_charge',          'quickbooks', 'create_charge',          'write','Charge a card via QuickBooks Payments (requires the com.intuit.quickbooks.payment scope).', 'approval', 140),
  ('quickbooks.refund_charge',          'quickbooks', 'refund_charge',          'write','Refund a QuickBooks Payments charge (requires the com.intuit.quickbooks.payment scope).', 'approval', 150),

  ('tally.list_companies',           'tally', 'list_companies',           'read',  'List the companies available on the connected Tally gateway.',                          'auto',     10),
  ('tally.list_ledgers',             'tally', 'list_ledgers',             'read',  'List the Tally chart of accounts (ledgers with their group and balances).',             'auto',     20),
  ('tally.get_trial_balance',        'tally', 'get_trial_balance',        'read',  'Fetch the Tally trial balance (ledger-wise opening and closing balances).',             'auto',     30),
  ('tally.get_profit_and_loss',      'tally', 'get_profit_and_loss',      'read',  'Fetch the Tally Profit & Loss statement for a period.',                                 'auto',     40),
  ('tally.get_balance_sheet',        'tally', 'get_balance_sheet',        'read',  'Fetch the Tally Balance Sheet as of a date.',                                           'auto',     50),
  ('tally.list_vouchers',            'tally', 'list_vouchers',            'read',  'List Tally vouchers (the day book) within a date range.',                               'auto',     60),
  ('tally.get_stock_summary',        'tally', 'get_stock_summary',        'read',  'Fetch the Tally stock summary (inventory items with closing quantity and value).',      'auto',     70),
  ('tally.list_bills_outstanding',   'tally', 'list_bills_outstanding',   'read',  'List outstanding receivable or payable bills as of a date.',                            'auto',     80),
  ('tally.create_or_update_ledger',  'tally', 'create_or_update_ledger',  'write', 'Create or alter Tally ledger masters (writes to the books).',                           'approval', 90),
  ('tally.get_ledger_balance',       'tally', 'get_ledger_balance',       'read',  'Get one ledger''s closing balance as of a date.',                                       'auto',     100),
  ('tally.get_ledger_statement',     'tally', 'get_ledger_statement',     'read',  'Get a ledger account statement (the vouchers affecting a ledger over a period).',       'auto',     110),
  ('tally.get_stock_item_balance',   'tally', 'get_stock_item_balance',   'read',  'Get one stock item''s closing quantity and value as of a date.',                        'auto',     120),
  ('tally.get_stock_item_statement', 'tally', 'get_stock_item_statement', 'read',  'Get a stock item movement statement (inward/outward over a period).',                   'auto',     130),
  ('tally.list_masters',             'tally', 'list_masters',             'read',  'List masters of a type: groups, voucher types, units, godowns, stock groups, cost centres, currencies.', 'auto', 140),
  ('tally.get_cash_flow',            'tally', 'get_cash_flow',            'read',  'Fetch the Tally Cash Flow report for a period.',                                        'auto',     150),
  ('tally.get_funds_flow',           'tally', 'get_funds_flow',           'read',  'Fetch the Tally Funds Flow report for a period.',                                       'auto',     160),
  ('tally.get_ratio_analysis',       'tally', 'get_ratio_analysis',       'read',  'Fetch the Tally Ratio Analysis report.',                                                'auto',     170),
  ('tally.get_gstr1',                'tally', 'get_gstr1',                'read',  'Fetch the Tally GSTR-1 (outward supplies) summary for a period.',                        'auto',     180),
  ('tally.get_gstr3b',               'tally', 'get_gstr3b',               'read',  'Fetch the Tally GSTR-3B summary for a period.',                                          'auto',     190),
  ('tally.create_voucher',           'tally', 'create_voucher',           'write', 'Create transaction vouchers (sales/purchase/payment/receipt/journal/contra) — writes to the books.', 'approval', 200),
  ('tally.create_group',             'tally', 'create_group',             'write', 'Create or alter Tally account groups (writes to the books).',                           'approval', 210),
  ('tally.create_stock_item',        'tally', 'create_stock_item',        'write', 'Create or alter Tally stock items (writes to the books).',                              'approval', 220),
  ('tally.create_cost_centre',       'tally', 'create_cost_centre',       'write', 'Create or alter Tally cost centres (writes to the books).',                             'approval', 230)
ON CONFLICT (id) DO UPDATE SET
  connector_id       = EXCLUDED.connector_id,
  name               = EXCLUDED.name,
  category           = EXCLUDED.category,
  description        = EXCLUDED.description,
  default_permission = EXCLUDED.default_permission,
  sort_order         = EXCLUDED.sort_order;

COMMIT;
