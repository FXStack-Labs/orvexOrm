// driver/tests/unit/transport/socket-errors.test.ts

import { describe, expect, test } from "bun:test";
import { DriverError } from "../../../src/protocol/envelope";
import { mapSocketError, mapTlsError } from "../../../src/transport/socket";

function withCode(code: unknown): Error {
  return Object.assign(new Error("boom 10.0.0.5"), { code });
}

describe("mapTlsError", () => {
  test.each([
    ["DEPTH_ZERO_SELF_SIGNED_CERT", "TLS_CERT_INVALID", false],
    ["ERR_TLS_CERT_ALTNAME_INVALID", "TLS_CERT_INVALID", false],
    ["UNABLE_TO_VERIFY_LEAF_SIGNATURE", "TLS_CERT_INVALID", false],
    // Node's other X509 verification codes: a path length over the CA's limit, a key too weak...
    ["PATH_LENGTH_EXCEEDED", "TLS_CERT_INVALID", false],
    ["UNSPECIFIED", "TLS_CERT_INVALID", false],
    ["UNABLE_TO_DECRYPT_CERT_SIGNATURE", "TLS_CERT_INVALID", false],
    ["UNABLE_TO_DECODE_ISSUER_PUBLIC_KEY", "TLS_CERT_INVALID", false],
    ["ERROR_IN_CERT_NOT_BEFORE_FIELD", "TLS_CERT_INVALID", false],
    ["ERROR_IN_CERT_NOT_AFTER_FIELD", "TLS_CERT_INVALID", false],
    ["ECONNRESET", "CONNECT_FAILED", true],
    ["EPIPE", "CONNECT_FAILED", true],
    ["ERR_SSL_WRONG_VERSION_NUMBER", "TLS_UNAVAILABLE", false],
  ])("%s becomes %s", (code, expected, retryable) => {
    const mapped = mapTlsError(withCode(code));
    expect(mapped.toEnvelope().error).toMatchObject({ code: expected, retryable });
    expect(mapped.message).not.toContain("10.0.0.5");
  });

  test("a code that fails the format check is reported as unknown", () => {
    const mapped = mapTlsError(withCode("bad code; <script>"));
    expect(mapped.code).toBe("TLS_UNAVAILABLE");
    expect(mapped.message).toContain("(unknown)");
    expect(mapped.message).not.toContain("script");
  });

  test("an error without code is TLS_UNAVAILABLE (unknown)", () => {
    expect(mapTlsError(new Error("x")).message).toContain("(unknown)");
  });

  test("a DriverError passes through unchanged", () => {
    const error = new DriverError("TLS_CERT_INVALID", "already typed");
    expect(mapTlsError(error)).toBe(error);
  });
});

describe("mapSocketError", () => {
  test.each(["ECONNRESET", "ECONNREFUSED", "ETIMEDOUT", "EHOSTUNREACH"])(
    "%s is a retryable CONNECT_FAILED naming the code",
    (code) => {
      const mapped = mapSocketError(withCode(code));
      expect(mapped).toMatchObject({ code: "CONNECT_FAILED", details: { retryable: true } });
      expect(mapped.message).toContain(code);
      expect(mapped.message).not.toContain("10.0.0.5");
    },
  );

  test.each([
    ["ENOTFOUND", "host name"],
    ["EAI_AGAIN", "DNS"],
    ["ECONNREFUSED", "port (or socketPath)"],
    ["ETIMEDOUT", "firewall"],
    ["EHOSTUNREACH", "network"],
    ["ENETUNREACH", "network"],
    ["ENOENT", "socket"],
  ])("%s adds a plain hint (%s) after the code", (code, hint) => {
    const mapped = mapSocketError(withCode(code));
    expect(mapped.message).toStartWith(`could not reach the database server (${code}): `);
    expect(mapped.message).toContain(hint);
    expect(mapped.message).not.toContain("10.0.0.5");
  });

  test("a code without a known cause gets no hint", () => {
    expect(mapSocketError(withCode("ECONNRESET")).message).toBe("could not reach the database server (ECONNRESET)");
  });

  test("an unknown or malformed code is reported as unknown", () => {
    expect(mapSocketError(withCode(42)).message).toContain("(unknown)");
    expect(mapSocketError(withCode("x".repeat(80))).message).toContain("(unknown)");
    expect(mapSocketError(null).message).toContain("(unknown)");
  });

  test("a DriverError passes through unchanged", () => {
    const error = new DriverError("PROTOCOL_ERROR", "typed");
    expect(mapSocketError(error)).toBe(error);
  });
});
