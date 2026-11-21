// driver/tests/unit/transport/socket-options.test.ts
// Plan §3.5: every database socket disables Nagle and enables TCP keepalive (30 s), so a
// half-open connection without a query timeout ends in CONNECTION_LOST instead of hanging.

import { afterEach, describe, expect, spyOn, test } from "bun:test";
import { createServer, type Server, Socket } from "node:net";
import { KEEPALIVE_DELAY_MS, openSocket } from "../../../src/transport/socket";

let server: Server | undefined;

afterEach(() => {
  server?.close();
  server = undefined;
});

function listen(): Promise<number> {
  return new Promise((resolve) => {
    server = createServer((socket) => socket.on("error", () => undefined));
    server.listen(0, "127.0.0.1", () => {
      const address = server?.address();
      resolve(typeof address === "object" && address !== null ? address.port : 0);
    });
  });
}

describe("openSocket options", () => {
  test("enables keepalive with a 30 s delay and disables Nagle", async () => {
    const keepAlive = spyOn(Socket.prototype, "setKeepAlive");
    const noDelay = spyOn(Socket.prototype, "setNoDelay");
    const port = await listen();

    const socket = await openSocket({
      endpoint: { kind: "tcp", host: "127.0.0.1", port },
      loopbackOnly: false,
      track: (created) => created,
    });
    socket.destroy();

    expect(KEEPALIVE_DELAY_MS).toBe(30_000);
    expect(keepAlive).toHaveBeenCalledWith(true, KEEPALIVE_DELAY_MS);
    expect(noDelay).toHaveBeenCalledWith(true);
    keepAlive.mockRestore();
    noDelay.mockRestore();
  });
});
