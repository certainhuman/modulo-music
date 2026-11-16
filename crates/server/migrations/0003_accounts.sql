-- People who can use the server, and the devices they are signed in on.

CREATE TABLE account (
    id            BLOB PRIMARY KEY NOT NULL,
    -- Compared without regard to case, so "Sam" and "sam" are one person.
    username      TEXT NOT NULL COLLATE NOCASE UNIQUE,
    -- An Argon2id hash in PHC string format. The password is never stored.
    password_hash TEXT NOT NULL,
    is_admin      INTEGER NOT NULL CHECK (is_admin IN (0, 1)),
    -- Unix seconds.
    created_at    INTEGER NOT NULL
) STRICT;

-- One row per signed-in device. Signing out deletes the row.
CREATE TABLE session (
    id           BLOB PRIMARY KEY NOT NULL,
    account_id   BLOB NOT NULL REFERENCES account (id) ON DELETE CASCADE,
    -- SHA-256 of the bearer token. Only the client ever holds the token, so
    -- a copy of this database does not let anyone sign in.
    token_hash   BLOB NOT NULL UNIQUE,
    device_name  TEXT NOT NULL,
    -- Unix seconds.
    created_at   INTEGER NOT NULL,
    last_used_at INTEGER NOT NULL
) STRICT;

CREATE INDEX session_by_account ON session (account_id);
