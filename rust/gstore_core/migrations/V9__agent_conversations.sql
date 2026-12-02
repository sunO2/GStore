-- Unified agent conversations: owner / profile / workspace / archive.
--
-- One `agent_session` table now backs the assistant, the browser page Q&A, the
-- script author and sub-agents. Ownership is the pair
-- (`owner_module`, `owner_instance`); `profile_id` selects the model/prompt
-- profile and `parent_id`/`root_id` express sub-agent trees.
--
-- Upgraded rows keep behaving exactly as before: every new column has a
-- constant default, so pre-v9 sessions land on assistant/main/active.
--
-- `ALTER TABLE ... ADD COLUMN` cannot be guarded with `IF NOT EXISTS` in
-- SQLite; that is safe here because refinery applies each migration exactly
-- once (the ledger table records the applied version).
--
-- `status` vocabulary: active | archived | deleted (soft delete; a session
-- centre can still list archived/deleted rows and purge them later).

ALTER TABLE agent_session ADD COLUMN profile_id TEXT NOT NULL DEFAULT 'assistant';
ALTER TABLE agent_session ADD COLUMN owner_module TEXT NOT NULL DEFAULT 'assistant';
ALTER TABLE agent_session ADD COLUMN owner_instance TEXT NOT NULL DEFAULT 'main';
ALTER TABLE agent_session ADD COLUMN parent_id TEXT;
ALTER TABLE agent_session ADD COLUMN root_id TEXT;
ALTER TABLE agent_session ADD COLUMN workspace_id TEXT;
ALTER TABLE agent_session ADD COLUMN status TEXT NOT NULL DEFAULT 'active';
ALTER TABLE agent_session ADD COLUMN context_json TEXT;
ALTER TABLE agent_session ADD COLUMN archived_at INTEGER;
ALTER TABLE agent_session ADD COLUMN deleted_at INTEGER;

-- Page-Q&A error bubbles are persisted as messages; keep the flag separate
-- from `tool_status` so a non-tool error can be restored with its styling.
ALTER TABLE agent_message ADD COLUMN is_error INTEGER NOT NULL DEFAULT 0
    CHECK(is_error IN (0,1));

-- Owner list (assistant history, one tab, one sub-agent task) filters by
-- status and pages by recency.
CREATE INDEX IF NOT EXISTS ix_agent_session_owner
    ON agent_session(owner_module, owner_instance, status, updated_at DESC);

-- Session centre: all conversations of one profile, newest first.
CREATE INDEX IF NOT EXISTS ix_agent_session_profile
    ON agent_session(profile_id, status, updated_at DESC);

-- Sub-agent tree walk.
CREATE INDEX IF NOT EXISTS ix_agent_session_root
    ON agent_session(root_id);

-- Conversation full-text search, same trigram setup as `agent_memory_fts`
-- (external content over `agent_message`, kept in sync by triggers).
CREATE VIRTUAL TABLE IF NOT EXISTS agent_message_fts USING fts5(
    text,
    content='agent_message',
    content_rowid='rowid',
    tokenize='trigram'
);

CREATE TRIGGER IF NOT EXISTS agent_message_fts_ai AFTER INSERT ON agent_message BEGIN
    INSERT INTO agent_message_fts(rowid, text) VALUES (new.rowid, new.text);
END;

CREATE TRIGGER IF NOT EXISTS agent_message_fts_ad AFTER DELETE ON agent_message BEGIN
    INSERT INTO agent_message_fts(agent_message_fts, rowid, text)
        VALUES ('delete', old.rowid, old.text);
END;

CREATE TRIGGER IF NOT EXISTS agent_message_fts_au AFTER UPDATE ON agent_message BEGIN
    INSERT INTO agent_message_fts(agent_message_fts, rowid, text)
        VALUES ('delete', old.rowid, old.text);
    INSERT INTO agent_message_fts(rowid, text) VALUES (new.rowid, new.text);
END;

-- Backfill the index for messages written before this migration.
INSERT INTO agent_message_fts(agent_message_fts) VALUES('rebuild');
