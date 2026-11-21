// driver/src/mysql/auth/index.ts
// Authentication plugins of OrvexORM 2.0: mysql_native_password and caching_sha2_password.
// Every other plugin (sha256_password, mysql_clear_password, client_ed25519, parsec...) is
// AUTH_UNSUPPORTED, with the way to switch the user to a supported one.

import { DriverError } from "../../protocol/envelope";
import { protocolError } from "../../transport/packet-reader";
import { NONCE_BYTES } from "../constants";
import type { Flavor } from "../handshake";
import { CACHING_SHA2, startCachingSha2 } from "./caching-sha2";
import { nativePasswordScramble } from "./native-password";
import type { AuthContext, AuthExchange } from "./types";

export type { AuthContext, AuthExchange } from "./types";

export const NATIVE_PASSWORD = "mysql_native_password";

export const SUPPORTED_PLUGINS: ReadonlySet<string> = new Set([NATIVE_PASSWORD, CACHING_SHA2]);

function startNative(context: AuthContext, nonce: Buffer): AuthExchange {
  return {
    plugin: NATIVE_PASSWORD,
    initialResponse: nativePasswordScramble(context.password(), nonce),
    method: () => NATIVE_PASSWORD,
    onMoreData() {
      throw protocolError("unexpected mysql_native_password data");
    },
  };
}

/** Plugin names come from the server: only a short, plain form is echoed in the message. */
function describePlugin(plugin: string): string {
  return /^[a-z0-9_]{1,64}$/i.test(plugin) ? plugin : "an unknown plugin";
}

/**
 * MySQL 8.4 disables mysql_native_password by default and 9.0 removed it: on MySQL the
 * supported target is caching_sha2_password. MariaDB has no caching_sha2_password.
 */
const SWITCH_HINT: Readonly<Record<Flavor, string>> = {
  mysql: "switch the user to caching_sha2_password: ALTER USER ... IDENTIFIED WITH caching_sha2_password BY '...'",
  mariadb:
    "switch the user to mysql_native_password: ALTER USER ... IDENTIFIED VIA mysql_native_password USING PASSWORD('...')",
};

export function unsupportedPlugin(plugin: string, flavor: Flavor): DriverError {
  return new DriverError(
    "AUTH_UNSUPPORTED",
    `the database user authenticates with ${describePlugin(plugin)}, which OrvexORM does not support; ` +
      SWITCH_HINT[flavor],
  );
}

export function startAuth(plugin: string, context: AuthContext, nonce: Buffer): AuthExchange {
  if (!SUPPORTED_PLUGINS.has(plugin)) throw unsupportedPlugin(plugin, context.flavor);
  // A short or empty scramble would let the server choose the response (replayable).
  if (nonce.length !== NONCE_BYTES) throw protocolError("the server scramble is not 20 bytes long");
  if (plugin === NATIVE_PASSWORD) return startNative(context, nonce);
  return startCachingSha2(context, nonce);
}
