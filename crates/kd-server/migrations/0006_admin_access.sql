-- Existing credentials do not have a recorded sign-in source.
ALTER TABLE refresh_tokens ADD COLUMN user_only INTEGER NOT NULL DEFAULT 1 CHECK (user_only IN (0, 1));

ALTER TABLE qr_logins ADD COLUMN user_only INTEGER NOT NULL DEFAULT 1 CHECK (user_only IN (0, 1));
ALTER TABLE qr_logins ADD COLUMN poll_token_hash TEXT;
ALTER TABLE qr_logins ADD COLUMN client_ip TEXT;
ALTER TABLE qr_logins ADD COLUMN user_agent TEXT;
ALTER TABLE qr_logins ADD COLUMN approved_auth_version BIGINT;
