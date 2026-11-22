// driver/tests/integration/greeting-tamper.test.ts
// The connection id of the MySQL greeting travels in clear before TLS starts: an on-path
// proxy can rewrite it. The KILL QUERY target must come from the authenticated channel,
// never from the greeting, or a timeout would stop another session's query.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { connect, createServer, type Server as NetServer } from "node:net";
import type { MysqlConnection } from "../../src/mysql/connection";
import { KillSwitch } from "../../src/mysql/kill-switch";
import { assertServersUp, CA, connectUrl, defaultUser, localUrl, MYSQL84, SHA2, TLS_SERVERS } from "./servers";

const GREETING_HEADER_BYTES = 4;
const PROTOCOL_VERSION_BYTES = 1;

/** Forwards both ways, rewriting only the connection id of the server greeting. */
function startTamperingProxy(
  upstreamPort: number,
  forgedId: () => number,
): Promise<{ port: number; server: NetServer }> {
  const server = createServer((client) => {
    const upstream = connect(upstreamPort, "127.0.0.1");
    let greetingSeen = false;
    upstream.on("data", (chunk) => {
      if (!greetingSeen) {
        greetingSeen = true;
        const versionEnd = chunk.indexOf(0, GREETING_HEADER_BYTES + PROTOCOL_VERSION_BYTES);
        chunk.writeUInt32LE(forgedId(), versionEnd + 1);
      }
      client.write(chunk);
    });
    client.on("data", (chunk) => upstream.write(chunk));
    client.on("error", () => upstream.destroy());
    upstream.on("error", () => client.destroy());
    client.on("close", () => upstream.destroy());
    upstream.on("close", () => client.destroy());
  });
  return new Promise((done) =>
    server.listen(0, "127.0.0.1", () => done({ port: (server.address() as { port: number }).port, server })),
  );
}

function urlOnPort(port: number): string {
  return localUrl({ ...MYSQL84, localPort: port }, SHA2, `sslmode=verify-full&${CA}`);
}

beforeAll(assertServersUp);

describe("KILL QUERY target under TLS", () => {
  let victim: MysqlConnection;
  let proxy: { port: number; server: NetServer };

  beforeAll(async () => {
    victim = await connectUrl(localUrl(MYSQL84, SHA2));
    proxy = await startTamperingProxy(MYSQL84.localPort, () => victim.connectionId);
  });

  afterAll(() => {
    victim.destroy();
    proxy.server.close();
  });

  test("a forged greeting id is not trusted: the id is read over the authenticated channel", async () => {
    const connection = await connectUrl(urlOnPort(proxy.port));
    try {
      expect(connection.tls).toBe(true);
      const { rows } = await connection.query("SELECT CONNECTION_ID() AS id");
      expect(connection.connectionId).toBe(rows[0]?.id as number);
      expect(connection.connectionId).not.toBe(victim.connectionId);
    } finally {
      connection.destroy();
    }
  });

  test("a timeout on the tampered connection does not stop another session's query", async () => {
    const kill = new KillSwitch(() => connectUrl(localUrl(MYSQL84, SHA2)));
    const connection = await connectUrl(urlOnPort(proxy.port));
    const started = performance.now();
    const victimSleep = victim.query("SELECT SLEEP(2) AS s");
    try {
      await expect(connection.query("SELECT SLEEP(3)", [], { timeoutMs: 200, canceller: kill })).rejects.toMatchObject({
        code: "QUERY_TIMEOUT",
      });
      const { rows } = await victimSleep;
      expect(rows[0]?.s).toBe(0);
      expect(performance.now() - started).toBeGreaterThan(1500);
    } finally {
      connection.destroy();
      kill.close();
    }
  });
});

describe.each(TLS_SERVERS)("$service: thread id over TLS", (server) => {
  test("matches CONNECTION_ID()", async () => {
    const connection = await connectUrl(localUrl(server, defaultUser(server), `sslmode=verify-full&${CA}`));
    try {
      const { rows } = await connection.query("SELECT CONNECTION_ID() AS id");
      expect(connection.connectionId).toBe(Number(rows[0]?.id));
    } finally {
      connection.destroy();
    }
  });
});
