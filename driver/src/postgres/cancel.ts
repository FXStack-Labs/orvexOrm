// driver/src/postgres/cancel.ts
// Server-side cancellation of a timed-out query (plan §3.6): a CancelRequest with the
// backend's process id and secret key, on a connection of its own to the address the main one
// reached, under the same TLS policy and peer check (the key is never sent in clear to a
// remote host).
// The server answers nothing and closes the socket once it has handled the request.
// Never rejects: the caller's grace period decides what happens to the connection. A
// request that could not be sent, or a connection without a key, is reported through onCancelFailure.

import type { Socket } from "node:net";
import type { Endpoint } from "../config/fields";
import { assertLoopbackPeer } from "../config/local-host";
import { DriverError } from "../protocol/envelope";
import { openSocket } from "../transport/socket";
import { cancelRequest } from "./messages";
import { negotiateTls } from "./ssl";
import { type PgConnectParams, socketEndpoint } from "./startup";

const CANCEL_TIMEOUT_MS = 5000;

export type CancelTarget = {
  readonly processId: number;
  readonly secretKey: Buffer;
  /**
   * The address the connection to cancel reached. A host name resolved again could name
   * another server (round-robin DNS, several poolers): the request goes to this address.
   */
  readonly peer?: Endpoint | null;
};

/** Resolves when the server closed the cancel connection, or after CANCEL_TIMEOUT_MS. */
function closed(socket: Socket): Promise<void> {
  return new Promise((resolve) => {
    const timer = setTimeout(() => socket.destroy(), CANCEL_TIMEOUT_MS);
    socket.once("close", () => {
      clearTimeout(timer);
      resolve();
    });
    socket.resume();
  });
}

async function send(params: PgConnectParams, target: CancelTarget, sockets: Socket[]): Promise<void> {
  const track = <T extends Socket>(socket: T): T => {
    sockets.push(socket);
    return socket;
  };
  const endpoint = socketEndpoint(params.endpoint);
  const loopback = params.tls.peerCheck === "loopback";
  // TLS still names the configured host (SNI, verify-full): only the address comes from the peer.
  const reach = target.peer ?? endpoint;
  let socket: Socket = await openSocket({ endpoint: reach, loopbackOnly: loopback, lookup: params.lookup, track });
  if (loopback) assertLoopbackPeer(socket.remoteAddress);
  if (params.tls.mode !== "none") socket = await negotiateTls(socket, endpoint, params.tls, params.ca, track);
  const done = closed(socket);
  socket.write(cancelRequest(target.processId, target.secretKey));
  await done;
}

export async function sendCancel(params: PgConnectParams, target: CancelTarget): Promise<void> {
  // Some servers and proxies never send BackendKeyData (protocol-flow): nothing to cancel with.
  if (target.secretKey.length === 0) {
    params.onCancelFailure?.("the server sent no BackendKeyData, so the statement cannot be cancelled");
    return;
  }
  const sockets: Socket[] = [];
  const timer = setTimeout(() => {
    for (const socket of sockets) socket.destroy();
  }, CANCEL_TIMEOUT_MS);
  try {
    await send(params, target, sockets);
  } catch (error) {
    // Unreachable server or TLS refused: the grace period ends the original connection, but
    // the statement may still complete on the server, so the failure is reported.
    const code = error instanceof DriverError ? error.code : "unexpected error";
    params.onCancelFailure?.(`the CancelRequest could not be sent: ${code}`);
  } finally {
    clearTimeout(timer);
    for (const socket of sockets) socket.destroy();
  }
}
