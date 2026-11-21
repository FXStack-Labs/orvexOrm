-- driver/tests/docker/init/mysql.sql
-- Test users for MySQL 8.0 and 8.4 (J2: transport and authentication).
CREATE USER 'orvex_sha2'@'%' IDENTIFIED WITH caching_sha2_password BY 'sha2-secret';
CREATE USER 'orvex_native'@'%' IDENTIFIED WITH mysql_native_password BY 'native-secret';
CREATE USER 'orvex_empty'@'%' IDENTIFIED WITH caching_sha2_password BY '';
CREATE USER 'orvex_sha256'@'%' IDENTIFIED WITH sha256_password BY 'sha256-secret';
CREATE USER 'orvex_tlsonly'@'%' IDENTIFIED WITH caching_sha2_password BY 'tls-secret' REQUIRE SSL;
GRANT ALL ON orvex_test.* TO 'orvex_sha2'@'%', 'orvex_native'@'%', 'orvex_empty'@'%', 'orvex_sha256'@'%', 'orvex_tlsonly'@'%';
