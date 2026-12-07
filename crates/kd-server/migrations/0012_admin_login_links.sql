CREATE TABLE admin_login_links (
    token_hash TEXT PRIMARY KEY NOT NULL,
    user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    auth_version BIGINT NOT NULL,
    expires_at BIGINT NOT NULL,
    used_at BIGINT
);
CREATE INDEX admin_login_links_user ON admin_login_links(user_id);

ALTER TABLE refresh_tokens ADD COLUMN admin_link INTEGER NOT NULL DEFAULT 0;
