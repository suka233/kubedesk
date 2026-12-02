CREATE TABLE login_failures (
    scope TEXT NOT NULL CHECK (scope IN ('account', 'pair', 'ip')),
    tenant_id TEXT NOT NULL,
    username TEXT NOT NULL,
    ip TEXT NOT NULL,
    failures INTEGER NOT NULL,
    latest_at BIGINT NOT NULL,
    second_at BIGINT NOT NULL DEFAULT 0,
    third_at BIGINT NOT NULL DEFAULT 0,
    locked_until BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (scope, tenant_id, username, ip)
);
CREATE INDEX login_failure_pair_ip ON login_failures(tenant_id, ip) WHERE scope = 'pair';
CREATE INDEX login_failure_expiry ON login_failures(latest_at) WHERE scope <> 'pair';

CREATE TABLE login_captchas (
    id_hash TEXT PRIMARY KEY NOT NULL,
    ip TEXT NOT NULL,
    answer_hash TEXT NOT NULL,
    expires_at BIGINT NOT NULL
);
CREATE INDEX login_captcha_expiry ON login_captchas(expires_at);

CREATE TABLE login_events (
    id TEXT PRIMARY KEY NOT NULL,
    tenant_id TEXT NOT NULL,
    at BIGINT NOT NULL,
    username TEXT,
    user_id TEXT,
    ip TEXT,
    user_agent TEXT,
    method TEXT NOT NULL,
    result TEXT NOT NULL,
    reason TEXT,
    external_token_hash TEXT UNIQUE
);
CREATE INDEX login_event_time ON login_events(tenant_id, at, id);
CREATE INDEX login_event_username ON login_events(tenant_id, username, at, id);
CREATE INDEX login_event_user ON login_events(tenant_id, user_id, at, id);
CREATE INDEX login_event_ip ON login_events(tenant_id, ip, at, id);
CREATE INDEX login_event_result ON login_events(tenant_id, result, at, id);
