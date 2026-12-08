// driver/src/fivem/random.ts
// Cryptographically secure random hex for the Studio CSP nonce pool (node:crypto), so
// hosts without /dev/urandom (Windows) still get a strong nonce (plan 2.0 Studio).

import { randomBytes } from "node:crypto";
import { DriverError } from "../protocol/envelope";

/** Upper bound on one request: 4 KiB covers a whole Studio session's nonces. */
export const MAX_RANDOM_BYTES = 4096;

/**
 * `count` cryptographically secure random bytes, as a lowercase hex string.
 * `count` crosses the Lua bridge, so it is untrusted: an integer in [1, MAX_RANDOM_BYTES],
 * else PARAMS_INVALID (a bad input, not a driver bug), naming no value.
 * @param count number of bytes to return
 * @returns `count * 2` lowercase hex characters
 */
export function secureRandomHex(count: unknown): string {
  if (typeof count !== "number" || !Number.isInteger(count) || count < 1 || count > MAX_RANDOM_BYTES) {
    throw new DriverError("PARAMS_INVALID", `randomBytes count must be an integer in [1, ${MAX_RANDOM_BYTES}]`);
  }
  return randomBytes(count).toString("hex");
}
