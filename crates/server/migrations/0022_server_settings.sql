-- Settings of the server as a whole that an administrator changes on the
-- Administration page, rather than with an environment variable.
--
-- 'contact': a web or email address sent, in the User-Agent, to the
-- services the server asks for metadata, pictures and lyrics. Where it is
-- not set, or empty, MODULO_CONTACT is used.

CREATE TABLE server_setting (
    key   TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
) STRICT;
