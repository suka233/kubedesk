CREATE TABLE tenants (
    id TEXT PRIMARY KEY NOT NULL
);
INSERT INTO tenants (id) VALUES ('default');

-- Keep the primary keys referenced by existing devices, tokens, and shares.
CREATE TABLE users_by_tenant (
    id TEXT PRIMARY KEY NOT NULL,
    username TEXT NOT NULL,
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
    last_login_at BIGINT,
    tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id),
    UNIQUE (tenant_id, username)
);
INSERT INTO users_by_tenant (
    id, username, password_hash, display_name, role, disabled, totp_secret, totp_pending,
    totp_pending_until, totp_last_step, auth_version, created_at, last_login_at
)
SELECT id, username, password_hash, display_name, role, disabled, totp_secret, totp_pending,
       totp_pending_until, totp_last_step, auth_version, created_at, last_login_at
FROM users;
DROP TABLE users;
ALTER TABLE users_by_tenant RENAME TO users;

CREATE TABLE groups_by_tenant (
    id TEXT PRIMARY KEY NOT NULL,
    name TEXT NOT NULL,
    description TEXT NOT NULL,
    tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id),
    UNIQUE (tenant_id, name)
);
INSERT INTO groups_by_tenant (id, name, description)
SELECT id, name, description FROM groups;
DROP TABLE groups;
ALTER TABLE groups_by_tenant RENAME TO groups;

CREATE TABLE policies_by_tenant (
    id TEXT NOT NULL,
    group_id TEXT UNIQUE REFERENCES groups(id) ON DELETE CASCADE,
    value TEXT NOT NULL,
    tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id),
    PRIMARY KEY (tenant_id, id)
);
INSERT INTO policies_by_tenant (id, group_id, value)
SELECT id, group_id, value FROM policies;
DROP TABLE policies;
ALTER TABLE policies_by_tenant RENAME TO policies;

ALTER TABLE devices ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE device_tags ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE address_books ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE sessions ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE audit_events ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE webhooks ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE agent_tokens ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE refresh_tokens ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE connection_codes ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);
ALTER TABLE qr_logins ADD COLUMN tenant_id TEXT NOT NULL DEFAULT 'default' REFERENCES tenants(id);

-- A NULL tenant identifies the shared server row.
ALTER TABLE settings ADD COLUMN tenant_id TEXT DEFAULT 'default' REFERENCES tenants(id);
INSERT INTO settings (id, tenant_id, value)
SELECT 'tenant:default', 'default', json_object(
    'server_name', json_extract(value, '$.server_name'),
    'registration_mode', json_extract(value, '$.registration_mode')
) FROM settings WHERE id = 'server';
UPDATE settings
SET tenant_id = NULL, value = json_remove(value, '$.server_name', '$.registration_mode')
WHERE id = 'server';

CREATE INDEX device_tenant ON devices(tenant_id);
CREATE INDEX book_tenant_owner ON address_books(tenant_id, owner_id);
CREATE INDEX session_tenant_active ON sessions(tenant_id, ended_at);
CREATE INDEX audit_tenant_at ON audit_events(tenant_id, at, id);
CREATE INDEX webhook_tenant ON webhooks(tenant_id);
CREATE INDEX agent_tenant ON agent_tokens(tenant_id);

-- Abort the transaction if rebuilding the tables left an invalid reference.
CREATE TEMP TABLE tenant_migration_check (
    violations INTEGER NOT NULL CHECK (violations = 0)
);
INSERT INTO tenant_migration_check SELECT COUNT(*) FROM pragma_foreign_key_check;
DROP TABLE tenant_migration_check;
