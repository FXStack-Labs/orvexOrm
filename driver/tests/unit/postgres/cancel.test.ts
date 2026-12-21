// driver/tests/unit/postgres/cancel.test.ts
// A CancelRequest that cannot be sent is reported (S12): the timed-out statement may still
// complete on the server, and operators must be able to see it.

import { describe, expect, test } from "bun:test";
import { createServer } from "node:net";
import { sendCancel } from "../../../src/postgres/cancel";
import { pgParams } from "../../support/pg-connect-params";

const TARGET = { processId: 1, secretKey: Buffer.from([1, 2, 3, 4]) };

/** A socket path nothing listens on: the connection fails at once, whatever runs in parallel. */
const MISSING_SOCKET = { kind: "socket", path: "/nonexistent-orvex-dir/.s.PGSQL.5432", port: 5432 } as const;
const SOCKET_CLEAR = { mode: "none", local: true, verified: false, peerCheck: "unix-socket" } as const;

describe("sendCancel", () => {
  test("an unreachable server is reported, without rejecting", async () => {
    const reasons: string[] = [];
    const params = pgParams(0, {
      endpoint: MISSING_SOCKET,
      tls: SOCKET_CLEAR,
      onCancelFailure: (reason) => reasons.push(reason),
    });
    await expect(sendCancel(params, TARGET)).resolves.toBeUndefined();
    expect(reasons).toEqual([expect.stringContaining("CancelRequest")]);
  });

  test("a delivered CancelRequest is not reported", async () => {
    const reasons: string[] = [];
    const server = createServer((socket) => socket.once("data", () => socket.end()));
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const { port } = server.address() as { port: number };
    await sendCancel(pgParams(port, { onCancelFailure: (reason) => reasons.push(reason) }), TARGET);
    server.close();
    expect(reasons).toEqual([]);
  });
});

describe("sendCancel without a key", () => {
  test("a server that sent no BackendKeyData gets no CancelRequest, and the reason is reported", async () => {
    const reasons: string[] = [];
    let connections = 0;
    const server = createServer((socket) => {
      connections += 1;
      socket.end();
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const { port } = server.address() as { port: number };
    const noKey = { processId: 0, secretKey: Buffer.alloc(0) };
    await sendCancel(pgParams(port, { onCancelFailure: (reason) => reasons.push(reason) }), noKey);
    server.close();
    expect(connections).toBe(0);
    expect(reasons).toEqual([expect.stringContaining("BackendKeyData")]);
  });
});
