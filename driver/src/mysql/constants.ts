// driver/src/mysql/constants.ts
// MySQL / MariaDB client-server protocol constants (from the protocol documentation).

/** Capability flags of the handshake (32 bits). */
export const CAPABILITIES = {
  LONG_PASSWORD: 1,
  FOUND_ROWS: 1 << 1,
  LONG_FLAG: 1 << 2,
  CONNECT_WITH_DB: 1 << 3,
  NO_SCHEMA: 1 << 4,
  COMPRESS: 1 << 5,
  ODBC: 1 << 6,
  LOCAL_FILES: 1 << 7,
  IGNORE_SPACE: 1 << 8,
  PROTOCOL_41: 1 << 9,
  INTERACTIVE: 1 << 10,
  SSL: 1 << 11,
  IGNORE_SIGPIPE: 1 << 12,
  TRANSACTIONS: 1 << 13,
  RESERVED: 1 << 14,
  SECURE_CONNECTION: 1 << 15,
  MULTI_STATEMENTS: 1 << 16,
  MULTI_RESULTS: 1 << 17,
  PS_MULTI_RESULTS: 1 << 18,
  PLUGIN_AUTH: 1 << 19,
  CONNECT_ATTRS: 1 << 20,
  PLUGIN_AUTH_LENENC_DATA: 1 << 21,
  CAN_HANDLE_EXPIRED_PASSWORDS: 1 << 22,
  SESSION_TRACK: 1 << 23,
  DEPRECATE_EOF: 1 << 24,
  OPTIONAL_RESULTSET_METADATA: 1 << 25,
  ZSTD: 1 << 26,
  QUERY_ATTRIBUTES: 1 << 27,
} as const;

/** First byte of a server response packet. */
export const PACKET = {
  OK: 0x00,
  AUTH_MORE_DATA: 0x01,
  LOCAL_INFILE: 0xfb,
  AUTH_SWITCH: 0xfe,
  ERR: 0xff,
} as const;

export const COMMAND = {
  QUIT: 0x01,
  QUERY: 0x03,
  PING: 0x0e,
  STMT_PREPARE: 0x16,
  STMT_EXECUTE: 0x17,
  STMT_CLOSE: 0x19,
} as const;

/** Column (and bind) types of the result set metadata. */
export const COLUMN_TYPE = {
  DECIMAL: 0,
  TINY: 1,
  SHORT: 2,
  LONG: 3,
  FLOAT: 4,
  DOUBLE: 5,
  NULL: 6,
  TIMESTAMP: 7,
  LONGLONG: 8,
  INT24: 9,
  DATE: 10,
  TIME: 11,
  DATETIME: 12,
  YEAR: 13,
  NEWDATE: 14,
  VARCHAR: 15,
  BIT: 16,
  JSON: 245,
  NEWDECIMAL: 246,
  ENUM: 247,
  SET: 248,
  TINY_BLOB: 249,
  MEDIUM_BLOB: 250,
  LONG_BLOB: 251,
  BLOB: 252,
  VAR_STRING: 253,
  STRING: 254,
  GEOMETRY: 255,
} as const;

export const COLUMN_FLAG = {
  NOT_NULL: 1,
  PRIMARY_KEY: 2,
  UNSIGNED: 32,
  BINARY: 128,
  ENUM: 256,
} as const;

/** Server status flags of OK packets. */
export const SERVER_STATUS = {
  IN_TRANSACTION: 0x0001,
  AUTOCOMMIT: 0x0002,
  MORE_RESULTS_EXISTS: 0x0008,
} as const;

/** Collation id of binary data (BLOB, VARBINARY, and every non-text column). */
export const BINARY_CHARSET = 63;

export const PROTOCOL_VERSION = 10;

/** utf8mb4 collation ids: utf8mb4_0900_ai_ci on MySQL 8, utf8mb4_general_ci on MariaDB. */
export const CHARSET_UTF8MB4 = { mysql: 255, mariadb: 45 } as const;

/** max_packet_size announced to the server (16 MiB; larger payloads are split). */
export const CLIENT_MAX_PACKET_SIZE = 0x01000000;

/** Zero bytes after the charset in SSLRequest and HandshakeResponse41. */
export const HANDSHAKE_FILLER_BYTES = 23;

/** Length of the authentication scramble (nonce) of the greeting and of AuthSwitchRequest. */
export const NONCE_BYTES = 20;

/** MariaDB 10.x prefixes its version with this so old replicas accept it. */
export const MARIADB_VERSION_PREFIX = "5.5.5-";
