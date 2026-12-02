CREATE TABLE devices (
    id TEXT PRIMARY KEY NOT NULL,
    pubkey BLOB NOT NULL UNIQUE,
    name TEXT NOT NULL,
    platform INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL
);
