// driver/tests/integration/mysql-connect.test.ts
// J2 against real servers: MySQL 8.0 and 8.4, MariaDB 10.4 and 11.4, local in clear text
// and remote over TLS (bridge address), every sslmode, wrong passwords, TLS-only users.
// Each server is tested with a user of its default plugin (caching_sha2_password on MySQL).

import { beforeAll, describe, expect, setDefaultTimeout, test } from "bun:test";
import { TEST_TIMEOUT_MS, waitUntil } from "../support/wait";
import {
  assertServersUp,
  CA,
  connectAndPing,
  connectUrl,
  defaultUser,
  hostUrl,
  localUrl,
  MYSQL_SERVERS,
  MYSQL84_UNNAMED_IP,
  OTHER_CA,
  remoteUrl,
  runAsRoot,
  SHA2,
  TLS_ONLY,
  TLS_SERVERS,
} from "./servers";

// Polling file: the deadline of waitUntil must end before the test does (support/wait.ts).
setDefaultTimeout(TEST_TIMEOUT_MS);

beforeAll(assertServersUp);

describe.each(TLS_SERVERS)("$service", (server) => {
  const USER = defaultUser(server);
  const WRONG = { user: USER.user, password: "not-the-password" };

  test("local host in clear text: connects, reports flavor and version, answers COM_PING", async () => {
    const connection = await connectAndPing(localUrl(server, USER));
    expect(connection.tls).toBe(false);
    expect(connection.flavor).toBe(server.flavor);
    expect(connection.serverVersion.startsWith(server.versionPrefix)).toBe(true);
    expect(connection.connectionId).toBeGreaterThan(0);
  });

  test("local host with TLS on request (verify-full, CA file, 127.0.0.1 in the certificate)", async () => {
    const connection = await connectAndPing(localUrl(server, USER, `sslmode=verify-full&${CA}`));
    expect(connection.tls).toBe(true);
  });

  test("remote host, default verify-full against the system store: TLS_CERT_INVALID", async () => {
    await expect(connectAndPing(remoteUrl(server, USER))).rejects.toMatchObject({ code: "TLS_CERT_INVALID" });
  });

  test("remote host, verify-full with the test CA", async () => {
    expect((await connectAndPing(remoteUrl(server, USER, `sslmode=verify-full&${CA}`))).tls).toBe(true);
  });

  test("remote host, verify-ca with the test CA", async () => {
    expect((await connectAndPing(remoteUrl(server, USER, `sslmode=verify-ca&${CA}`))).tls).toBe(true);
  });

  // With caching_sha2_password, require only works once the server cache knows the user
  // (ADR 0003): the verify-ca login just before warms it.
  test("remote host, require (self-signed accepted without verification)", async () => {
    await connectAndPing(remoteUrl(server, USER, `sslmode=verify-ca&${CA}`));
    expect((await connectAndPing(remoteUrl(server, USER, "sslmode=require"))).tls).toBe(true);
  });

  test("remote host, verify-ca with a CA that did not sign the certificate: TLS_CERT_INVALID", async () => {
    await expect(connectAndPing(remoteUrl(server, USER, `sslmode=verify-ca&${OTHER_CA}`))).rejects.toMatchObject({
      code: "TLS_CERT_INVALID",
    });
  });

  test("wrong password in clear text: AUTH_FAILED (errno 1045)", async () => {
    await expect(connectAndPing(localUrl(server, WRONG))).rejects.toMatchObject({
      code: "AUTH_FAILED",
      details: { dbCode: 1045 },
    });
  });

  test("wrong password over remote TLS: AUTH_FAILED", async () => {
    await expect(connectAndPing(remoteUrl(server, WRONG, `sslmode=verify-ca&${CA}`))).rejects.toMatchObject({
      code: "AUTH_FAILED",
    });
  });

  test("a REQUIRE SSL user is refused in clear text and accepted over TLS", async () => {
    await expect(connectAndPing(localUrl(server, TLS_ONLY))).rejects.toMatchObject({ code: "AUTH_FAILED" });
    expect((await connectAndPing(remoteUrl(server, TLS_ONLY, `sslmode=verify-ca&${CA}`))).tls).toBe(true);
  });

  test("a user without password", async () => {
    const empty = { user: "orvex_empty", password: "" };
    expect((await connectAndPing(localUrl(server, empty))).tls).toBe(false);
  });
});

// Bun skips the host name check on an upgraded socket: the driver checks it itself.
describe("verify-full checks the host name, not only the chain", () => {
  test("a certificate signed by the trusted CA but not naming the address: TLS_CERT_INVALID", async () => {
    await expect(connectAndPing(hostUrl(MYSQL84_UNNAMED_IP, SHA2, `sslmode=verify-full&${CA}`))).rejects.toMatchObject({
      code: "TLS_CERT_INVALID",
      message: expect.stringContaining("ALTNAME"),
    });
  });

  test("verify-ca on the same address checks the chain only and connects", async () => {
    expect((await connectAndPing(hostUrl(MYSQL84_UNNAMED_IP, SHA2, `sslmode=verify-ca&${CA}`))).tls).toBe(true);
  });
});

// MySQL 8.0.24+ sends ERR 4031 (sequence id 0) before closing an idle connection.
describe.each(MYSQL_SERVERS)("$service: idle timeout", (server) => {
  const IDLE_TIMEOUT_S = 2;
  /** Above the idle timeout, below the test's own 10 s. */
  const CLOSE_DEADLINE_MS = 6000;

  test("the unsolicited ERR 4031 fails the connection as a retryable CONNECTION_LOST", async () => {
    runAsRoot(server.service, `SET GLOBAL wait_timeout = ${IDLE_TIMEOUT_S}`);
    let connection: Awaited<ReturnType<typeof connectUrl>>;
    try {
      connection = await connectUrl(localUrl(server, SHA2));
    } finally {
      runAsRoot(server.service, "SET GLOBAL wait_timeout = DEFAULT");
    }
    // The connection sees the ERR 4031 and the close while idle: poll for it (A-13).
    await waitUntil(() => !connection.isOpen, { deadlineMs: CLOSE_DEADLINE_MS });
    await expect(connection.ping()).rejects.toMatchObject({
      code: "CONNECTION_LOST",
      details: { dbCode: 4031, retryable: true },
    });
    connection.destroy();
  }, 10_000);
});
