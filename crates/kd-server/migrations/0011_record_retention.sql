CREATE INDEX session_ended ON sessions(ended_at) WHERE ended_at IS NOT NULL;
CREATE INDEX login_event_at ON login_events(at);
CREATE INDEX device_last_ip_seen ON devices(last_seen_at) WHERE last_ip IS NOT NULL;
CREATE INDEX platform_ban_inactive ON platform_bans(
    COALESCE(MIN(revoked_at, expires_at), revoked_at, expires_at)
);
