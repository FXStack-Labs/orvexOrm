// driver/src/mysql/connect.ts
// Opening sequence: socket, loopback peer check, greeting, optional TLS upgrade
// (SSLRequest), HandshakeResponse41, authentication. Nothing that carries a credential
// is sent before the peer check and the TLS upgrade (ADR 0003).

import type { Socket } from "node:net";
import type { TLSSocket } from "node:tls";
import type { Endpoint } from "../config/fields";
import { type AllLookup, assertLoopbackPeer } from "../config/local-host";
import { type EncryptedPolicy, type TlsPolicy, tlsConnectOptions } from "../config/tls-policy";
import { DriverError } from "../protocol/envelope";
import { openSocket, type SocketTracker, upgradeToTls } from "../transport/socket";
import { type AuthContext, NATIVE_PASSWORD, SUPPORTED_PLUGINS, startAuth } from "./auth";
import { authenticate } from "./auth-flow";
import { PacketChannel } from "./channel";
import { CAPABILITIES as C } from "./constants";
import { DEFAULT_MAX_PACKET_BYTES, HANDSHAKE_MAX_PACKET_BYTES, MysqlFramer } from "./framing";
import {
  assertSupportedServer,
  buildHandshakeResponse,
  buildSslRequest,
  charsetFor,
  clientCapabilities,
  type Flavor,
  parseGreeting,
  type ServerGreeting,
} from "./handshake";
import type { ResultLimits } from "./result-set";
import type { StatementCounters } from "./statements";
import type { DecodeSettings } from "./values";

export type MysqlConnectParams = {
  readonly endpoint: Endpoint;
  readonly user: string;
  /** Read only while building an authentication response. */
  readonly password: () => string;
  readonly database: string | null;
  readonly tls: TlsPolicy;
  /** Content of the sslrootcert file, when the policy names one. */
  readonly ca?: Buffer | undefined;
  readonly connectTimeoutMs: number;
  /** Deadline of one command once connected (COM_PING); connectTimeoutMs by default. */
  readonly commandTimeoutMs?: number | undefined;
  readonly maxPacketBytes?: number | undefined;
  /** Base resolver for the local host name (tests). */
  readonly lookup?: AllLookup | undefined;
  /** Time zone and size limits of query results; the configuration defaults otherwise. */
  readonly results?: ResultSettings | undefined;
  /** Prepared statements kept per connection (64 by default). */
  readonly statementCacheSize?: number | undefined;
  /** Shared hit and miss counters of the statement caches (stats()). */
  readonly statementCounters?: StatementCounters | undefined;
  /** How long a timed-out query may take to stop after KILL QUERY before the socket is destroyed. */
  readonly cancelGraceMs?: number | undefined;
  /**
   * Internal: a fixed statement run once the session is set up, within connectTimeoutMs (the
   * isolation level of a pooled connection, from a closed list; never free text).
   */
  readonly setupSql?: readonly string[] | undefined;
};

export type ResultSettings = DecodeSettings & ResultLimits;

export type Established = {
  readonly socket: Socket;
  readonly channel: PacketChannel;
  readonly greeting: ServerGreeting;
  readonly tls: boolean;
  readonly authMethod: string;
};

const TLS_UNAVAILABLE =
  "the database server does not offer TLS, which this connection requires; enable TLS on the server " +
  "(ssl_cert and ssl_key), or connect through localhost";

function authContext(params: MysqlConnectParams, encrypted: boolean, flavor: Flavor): AuthContext {
  const viaSocket = params.endpoint.kind === "socket";
  return {
    password: params.password,
    secureTransport: viaSocket || (encrypted && params.tls.verified),
    rsaAllowed: !viaSocket && params.tls.local,
    flavor,
  };
}

async function secure(
  channel: PacketChannel,
  params: MysqlConnectParams,
  sslRequest: Buffer,
  track: SocketTracker,
): Promise<TLSSocket> {
  const { endpoint } = params;
  if (endpoint.kind !== "tcp") throw new DriverError("INTERNAL_ERROR", "TLS requested on a local socket");
  await channel.write(sslRequest);
  const plain = channel.detach();
  const policy = params.tls as EncryptedPolicy;
  const options = tlsConnectOptions(policy, endpoint.host, params.ca);
  // verify-full: the host name is checked explicitly, whatever the runtime does (Bun skips it).
  const identityHost = policy.mode === "verify-full" ? endpoint.host : null;
  const tlsSocket = await upgradeToTls(plain, options, track, identityHost);
  channel.attach(tlsSocket);
  return tlsSocket;
}

export async function establish(params: MysqlConnectParams, track: SocketTracker): Promise<Established> {
  const maxPacketBytes = params.maxPacketBytes ?? DEFAULT_MAX_PACKET_BYTES;
  const framer = new MysqlFramer(Math.min(HANDSHAKE_MAX_PACKET_BYTES, maxPacketBytes));
  const channel = new PacketChannel(framer);
  let socket: Socket = await openSocket({
    endpoint: params.endpoint,
    loopbackOnly: params.tls.peerCheck === "loopback",
    lookup: params.lookup,
    track,
  });
  if (params.tls.peerCheck === "loopback") assertLoopbackPeer(socket.remoteAddress);
  channel.attach(socket);
  const encrypted = params.tls.mode !== "none";
  const greeting = parseGreeting(await channel.read(), { encrypted });
  assertSupportedServer(greeting);
  if (encrypted && (greeting.capabilities & C.SSL) === 0) throw new DriverError("TLS_UNAVAILABLE", TLS_UNAVAILABLE);
  const capabilities = clientCapabilities(greeting.capabilities, {
    tls: encrypted,
    database: params.database !== null,
  });
  const charset = charsetFor(greeting.flavor);
  if (encrypted) socket = await secure(channel, params, buildSslRequest(capabilities, charset), track);
  const context = authContext(params, encrypted, greeting.flavor);
  const plugin = SUPPORTED_PLUGINS.has(greeting.authPlugin) ? greeting.authPlugin : NATIVE_PASSWORD;
  const exchange = startAuth(plugin, context, greeting.nonce);
  await channel.write(
    buildHandshakeResponse({
      capabilities,
      charset,
      user: params.user,
      authResponse: exchange.initialResponse,
      database: params.database,
      authPlugin: exchange.plugin,
    }),
  );
  const authMethod = await authenticate(channel, exchange, context);
  framer.setMaxPacketBytes(maxPacketBytes);
  channel.endCommand();
  return { socket, channel, greeting, tls: encrypted, authMethod };
}
