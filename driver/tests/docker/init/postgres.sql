-- driver/tests/docker/init/postgres.sql
-- Test roles for PostgreSQL 14 and 17 (J5: authentication, TLS, session parameters).
CREATE ROLE orvex_scram LOGIN PASSWORD 'scram-secret';
SET password_encryption = 'md5';
CREATE ROLE orvex_md5 LOGIN PASSWORD 'md5-secret';
RESET password_encryption;
CREATE ROLE orvex_clear LOGIN PASSWORD 'clear-secret';
CREATE ROLE orvex_tlsonly LOGIN PASSWORD 'tls-secret';
-- A role default the driver's startup parameters must override (or the connection is refused).
CREATE ROLE orvex_scoff LOGIN PASSWORD 'scoff-secret';
ALTER ROLE orvex_scoff SET standard_conforming_strings = off;
GRANT ALL ON DATABASE orvex_test TO orvex_scram, orvex_md5, orvex_clear, orvex_tlsonly, orvex_scoff;
GRANT ALL ON SCHEMA public TO orvex_scram, orvex_md5, orvex_clear, orvex_tlsonly, orvex_scoff;
