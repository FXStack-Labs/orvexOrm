// driver/src/mysql/auth/caching-sha2.ts
// caching_sha2_password: fast path (scramble checked against the server cache), or full
// authentication: password in clear over a secure transport (verified TLS, Unix socket),
// or RSA-encrypted on local TCP only. Anything else is refused (plan §3.2, ADR 0003).

import { createHash } from "node:crypto";
import { DriverError } from "../../protocol/envelope";
import { protocolError } from "../../transport/packet-reader";
import { encryptPasswordRsa } from "./rsa";
import type { AuthContext, AuthExchange } from "./types";
import { xorWith } from "./xor";

export const CACHING_SHA2 = "caching_sha2_password";

const FAST_AUTH_SUCCESS = 0x03;
const PERFORM_FULL_AUTH = 0x04;
const REQUEST_PUBLIC_KEY = 0x02;

/**
 * Happens on the first login after a server restart or FLUSH PRIVILEGES (empty cache), then
 * stops once any client has warmed the cache: the message says so, and gives the lasting fix.
 */
const FULL_AUTH_REFUSED =
  "the server has no cached credential for this user (its caching_sha2_password cache is empty after a " +
  "restart or FLUSH PRIVILEGES), so it asks for the password itself, which OrvexORM only sends over verified " +
  "TLS, a local socket or a local TCP connection; use sslmode=verify-ca with sslrootcert=<CA file> " +
  "(or verify-full) to fix this for good";

function sha256(...parts: Buffer[]): Buffer {
  const hash = createHash("sha256");
  for (const part of parts) hash.update(part);
  return hash.digest();
}

/** SHA256(password) XOR SHA256(SHA256(SHA256(password)) + nonce). */
export function cachingSha2Scramble(password: string, nonce: Buffer): Buffer {
  if (password === "") return Buffer.alloc(0);
  const stage1 = sha256(Buffer.from(password, "utf8"));
  return xorWith(stage1, sha256(sha256(stage1), nonce));
}

type Step = "scrambled" | "awaiting-key" | "done";

export function startCachingSha2(context: AuthContext, nonce: Buffer): AuthExchange {
  let step: Step = "scrambled";
  let method = `${CACHING_SHA2}/fast`;

  const fullAuth = (): Buffer => {
    if (context.secureTransport) {
      step = "done";
      method = `${CACHING_SHA2}/full-clear`;
      return Buffer.from(`${context.password()}\0`, "utf8");
    }
    if (context.rsaAllowed) {
      step = "awaiting-key";
      return Buffer.from([REQUEST_PUBLIC_KEY]);
    }
    // Depends on the server cache, which the next login of another client refills: the
    // breaker retries with its short backoff instead of waiting 5 minutes (A-07).
    throw new DriverError("AUTH_UNSUPPORTED", FULL_AUTH_REFUSED, { retryable: true });
  };

  const onScrambled = (data: Buffer): Buffer | null => {
    if (data.length === 1 && data[0] === FAST_AUTH_SUCCESS) {
      step = "done";
      return null;
    }
    if (data.length === 1 && data[0] === PERFORM_FULL_AUTH) return fullAuth();
    throw protocolError("unexpected caching_sha2_password status");
  };

  return {
    plugin: CACHING_SHA2,
    initialResponse: cachingSha2Scramble(context.password(), nonce),
    method: () => method,
    onMoreData(data) {
      if (step === "scrambled") return onScrambled(data);
      if (step === "awaiting-key") {
        step = "done";
        method = `${CACHING_SHA2}/full-rsa`;
        return encryptPasswordRsa(context.password(), nonce, data);
      }
      throw protocolError("unexpected caching_sha2_password data");
    },
  };
}
