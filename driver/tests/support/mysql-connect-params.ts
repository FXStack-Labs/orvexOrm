// driver/tests/support/mysql-connect-params.ts
// Connection parameters and TLS policies for connection tests against the fake server.

import type { ClearPolicy, EncryptedPolicy } from "../../src/config/tls-policy";
import type { MysqlConnectParams } from "../../src/mysql/connection";

export const PASSWORD = "s3cret-sentinel";

export const LOOPBACK_CLEAR: ClearPolicy = { mode: "none", local: true, verified: false, peerCheck: "loopback" };
export const SOCKET_CLEAR: ClearPolicy = { mode: "none", local: true, verified: false, peerCheck: "unix-socket" };
export const REMOTE_VERIFY_FULL: EncryptedPolicy = {
  mode: "verify-full",
  local: false,
  verified: true,
  peerCheck: "none",
  rootCert: null,
};

export function tcpParams(port: number, overrides: Partial<MysqlConnectParams> = {}): MysqlConnectParams {
  return {
    endpoint: { kind: "tcp", host: "127.0.0.1", port },
    user: "orvex",
    password: () => PASSWORD,
    database: "game",
    tls: LOOPBACK_CLEAR,
    connectTimeoutMs: 2000,
    ...overrides,
  };
}
