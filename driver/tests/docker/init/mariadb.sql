-- driver/tests/docker/init/mariadb.sql
-- Test users for MariaDB 10.4 and 11.4 (J2: transport and authentication).
INSTALL SONAME 'auth_ed25519';
CREATE USER 'orvex_native'@'%' IDENTIFIED VIA mysql_native_password USING PASSWORD('native-secret');
CREATE USER 'orvex_empty'@'%' IDENTIFIED VIA mysql_native_password USING PASSWORD('');
CREATE USER 'orvex_ed25519'@'%' IDENTIFIED VIA ed25519 USING PASSWORD('ed-secret');
CREATE USER 'orvex_tlsonly'@'%' IDENTIFIED VIA mysql_native_password USING PASSWORD('tls-secret') REQUIRE SSL;
GRANT ALL ON orvex_test.* TO 'orvex_native'@'%', 'orvex_empty'@'%', 'orvex_ed25519'@'%', 'orvex_tlsonly'@'%';
