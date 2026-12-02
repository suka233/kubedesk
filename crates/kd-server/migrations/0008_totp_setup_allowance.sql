ALTER TABLE users ADD COLUMN totp_setup_allowed_until BIGINT;

-- Administrator setup started before the trust check must be started again.
UPDATE users SET totp_pending = NULL, totp_pending_until = NULL
WHERE role = 'admin' AND totp_secret IS NULL AND totp_pending IS NOT NULL;
