CREATE TABLE users (
    id TEXT PRIMARY KEY NOT NULL,
    username TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    display_name TEXT NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('admin', 'user')),
    disabled INTEGER NOT NULL DEFAULT 0,
    totp_secret TEXT,
    totp_pending TEXT,
    totp_pending_until BIGINT,
    totp_last_step BIGINT NOT NULL DEFAULT -1,
    auth_version BIGINT NOT NULL DEFAULT 0,
    created_at BIGINT NOT NULL,
    last_login_at BIGINT
);
CREATE TABLE refresh_tokens (
    token_hash TEXT PRIMARY KEY NOT NULL,
    user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    expires_at BIGINT NOT NULL,
    created_at BIGINT NOT NULL
);
CREATE INDEX refresh_user ON refresh_tokens(user_id);
CREATE TABLE groups (
    id TEXT PRIMARY KEY NOT NULL,
    name TEXT NOT NULL UNIQUE,
    description TEXT NOT NULL
);
ALTER TABLE devices ADD COLUMN alias TEXT;
ALTER TABLE devices ADD COLUMN owner_id TEXT REFERENCES users(id) ON DELETE SET NULL;
ALTER TABLE devices ADD COLUMN group_id TEXT REFERENCES groups(id) ON DELETE SET NULL;
ALTER TABLE devices ADD COLUMN os_version TEXT NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN app_version TEXT NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN claim_hash TEXT;
ALTER TABLE devices ADD COLUMN claim_expires_at BIGINT;
UPDATE devices SET created_at = created_at * 1000, last_seen_at = last_seen_at * 1000;
CREATE INDEX device_owner ON devices(owner_id);
CREATE TABLE device_tags (
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE ON UPDATE CASCADE,
    tag TEXT NOT NULL,
    PRIMARY KEY (device_id, tag)
);
CREATE TABLE address_books (
    id TEXT PRIMARY KEY NOT NULL,
    owner_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name TEXT NOT NULL
);
CREATE TABLE address_book_entries (
    id TEXT PRIMARY KEY NOT NULL,
    book_id TEXT NOT NULL REFERENCES address_books(id) ON DELETE CASCADE,
    device_id TEXT NOT NULL,
    alias TEXT NOT NULL,
    tags TEXT NOT NULL,
    note TEXT NOT NULL
);
CREATE INDEX entry_book ON address_book_entries(book_id);
CREATE TABLE address_book_shares (
    book_id TEXT NOT NULL REFERENCES address_books(id) ON DELETE CASCADE,
    user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    PRIMARY KEY (book_id, user_id)
);
CREATE TABLE policies (
    id TEXT PRIMARY KEY NOT NULL,
    group_id TEXT UNIQUE REFERENCES groups(id) ON DELETE CASCADE,
    value TEXT NOT NULL
);
CREATE TABLE sessions (
    id TEXT PRIMARY KEY NOT NULL,
    controller_device_id TEXT NOT NULL,
    controller_user_id TEXT REFERENCES users(id) ON DELETE SET NULL,
    device_id TEXT NOT NULL,
    device_key BYTEA NOT NULL,
    controller_connection BIGINT NOT NULL,
    device_connection BIGINT NOT NULL,
    path TEXT NOT NULL CHECK (path IN ('direct', 'relay')),
    started_at BIGINT NOT NULL,
    ended_at BIGINT,
    bytes BIGINT NOT NULL DEFAULT 0,
    confirmed INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX session_target ON sessions(device_id, ended_at);
CREATE TABLE audit_events (
    id TEXT PRIMARY KEY NOT NULL,
    at BIGINT NOT NULL,
    type TEXT NOT NULL,
    actor TEXT NOT NULL,
    device_id TEXT,
    detail TEXT NOT NULL
);
CREATE INDEX audit_at ON audit_events(at, id);
CREATE INDEX audit_device ON audit_events(device_id, at);
CREATE TABLE webhooks (
    id TEXT PRIMARY KEY NOT NULL,
    url TEXT NOT NULL,
    events TEXT NOT NULL,
    secret TEXT NOT NULL
);
CREATE TABLE webhook_deliveries (
    id TEXT PRIMARY KEY NOT NULL,
    webhook_id TEXT NOT NULL REFERENCES webhooks(id) ON DELETE CASCADE,
    payload TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_attempt_at BIGINT NOT NULL
);
CREATE INDEX delivery_due ON webhook_deliveries(next_attempt_at);
CREATE TABLE agent_tokens (
    id TEXT PRIMARY KEY NOT NULL,
    user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    scopes TEXT NOT NULL,
    device_ids TEXT NOT NULL,
    expires_at BIGINT,
    created_at BIGINT NOT NULL,
    last_used_at BIGINT
);
CREATE TABLE settings (
    id TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
);
CREATE TABLE connection_codes (
    code_hash TEXT PRIMARY KEY NOT NULL,
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE ON UPDATE CASCADE,
    user_id TEXT REFERENCES users(id) ON DELETE CASCADE,
    agent_token_id TEXT REFERENCES agent_tokens(id) ON DELETE CASCADE,
    scopes TEXT NOT NULL,
    expires_at BIGINT NOT NULL
);
CREATE TABLE qr_logins (
    id TEXT PRIMARY KEY NOT NULL,
    expires_at BIGINT NOT NULL,
    approved_user_id TEXT REFERENCES users(id) ON DELETE CASCADE
);
