// driver/src/postgres/ssl.ts
// SSLRequest negotiation (plan §3.1 and §3.3): the server answers one unframed byte, "S"
// (go ahead with TLS) or "N" (no TLS). Anything received with or after that byte, before
// the TLS handshake, is clear text nobody asked for (an injection): PROTOCOL_ERROR.

import type { Socket } from "node:net";
import type { TLSSocket } from "node:tls";
import type { Endpoint } from "../config/fields";
import { type EncryptedPolicy, tlsConnectOptions } from "../config/tls-policy";
import { DriverError } from "../protocol/envelope";
import { protocolError } from "../transport/packet-reader";
import { mapSocketError, type SocketTracker, upgradeToTls } from "../transport/socket";
import { sslRequest } from "./messages";

const TLS_UNAVAILABLE =
  "the database server does not offer TLS, which this connection requires; enable TLS on the server " +
  "(ssl = on in postgresql.conf), or connect through localhost";
const ACCEPT = 0x53;
const REFUSE = 0x4e;

/** Sends SSLRequest and reads the one-byte answer; the socket is paused and released afterwards. */
function askForTls(socket: Socket): Promise<number> {
  return new Promise((resolve, reject) => {
    const cleanup = () => {
      socket.off("data", onData);
      socket.off("error", onError);
      socket.off("close", onClose);
    };
    const onData = (chunk: Buffer) => {
      socket.pause();
      cleanup();
      if (chunk.length !== 1) reject(protocolError("clear-text data received after the TLS request"));
      else resolve(chunk[0] as number);
    };
    const onError = (error: Error) => {
      cleanup();
      reject(mapSocketError(error));
    };
    const onClose = () => {
      cleanup();
      reject(new DriverError("CONNECT_FAILED", "the database server closed the connection", { retryable: true }));
    };
    socket.on("data", onData);
    socket.once("error", onError);
    socket.once("close", onClose);
    socket.write(sslRequest());
  });
}

/** Upgrades the socket to TLS per policy; TLS_UNAVAILABLE when the server refuses it. */
export async function negotiateTls(
  socket: Socket,
  endpoint: Endpoint,
  policy: EncryptedPolicy,
  ca: Buffer | undefined,
  track: SocketTracker,
): Promise<TLSSocket> {
  if (endpoint.kind !== "tcp") throw new DriverError("INTERNAL_ERROR", "TLS requested on a local socket");
  const answer = await askForTls(socket);
  if (answer === REFUSE) throw new DriverError("TLS_UNAVAILABLE", TLS_UNAVAILABLE);
  if (answer !== ACCEPT) throw protocolError("unexpected answer to the TLS request");
  const options = tlsConnectOptions(policy, endpoint.host, ca);
  // verify-full: the host name is checked explicitly, whatever the runtime does (Bun skips it).
  const identityHost = policy.mode === "verify-full" ? endpoint.host : null;
  return upgradeToTls(socket, options, track, identityHost);
}
