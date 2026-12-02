ALTER TABLE devices ADD COLUMN last_ip TEXT;
ALTER TABLE sessions ADD COLUMN controller_ip TEXT;
ALTER TABLE sessions ADD COLUMN device_ip TEXT;

CREATE TABLE platform_bans (
    id TEXT PRIMARY KEY NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('device', 'ip')),
    value TEXT NOT NULL,
    reason TEXT NOT NULL,
    actor TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    expires_at INTEGER,
    revoked_at INTEGER,
    revoked_by TEXT
);
CREATE INDEX platform_ban_subject ON platform_bans(kind, value) WHERE revoked_at IS NULL;
CREATE INDEX platform_ban_created ON platform_bans(created_at, id);

CREATE TABLE platform_events (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    at INTEGER NOT NULL,
    type TEXT NOT NULL,
    detail TEXT NOT NULL
);
CREATE INDEX platform_event_at ON platform_events(at);

CREATE INDEX device_last_seen ON devices(last_seen_at, id);
CREATE INDEX session_started ON sessions(started_at, id);
CREATE INDEX session_active ON sessions(ended_at) WHERE ended_at IS NULL;
