// driver/src/mysql/auth/types.ts

import type { Flavor } from "../handshake";

export type AuthContext = {
  /** Read only when a response is built; never stored. */
  readonly password: () => string;
  /** Verified TLS (verify-ca, verify-full) or a Unix socket: the password may travel as is. */
  readonly secureTransport: boolean;
  /** Local TCP connection (peer checked on the loopback): RSA full authentication allowed. */
  readonly rsaAllowed: boolean;
  /** Server flavor, from the greeting: the remediation hints differ (ALTER USER syntax). */
  readonly flavor: Flavor;
};

/** One authentication plugin exchange, started from a nonce. */
export type AuthExchange = {
  readonly plugin: string;
  readonly initialResponse: Buffer;
  /** Handles AuthMoreData (without its 0x01 byte): the packet to send, or null to wait. */
  onMoreData(data: Buffer): Buffer | null;
  /** How the authentication went, for diagnostics ("caching_sha2_password/fast"...). */
  method(): string;
};
