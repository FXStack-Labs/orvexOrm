// driver/tests/unit/pool/breaker.test.ts

import { describe, expect, test } from "bun:test";
import type { Logger } from "../../../src/fivem/log";
import { Breaker, DEFAULT_BREAKER_SETTINGS, isPermanentFailure } from "../../../src/pool/breaker";
import { DriverError } from "../../../src/protocol/envelope";

function recordingLogger(): Logger & { lines: string[] } {
  const lines: string[] = [];
  return {
    lines,
    warn: (message) => lines.push(`warn ${message}`),
    error: (message) => lines.push(`error ${message}`),
  };
}

const REFUSED = new DriverError("CONNECT_FAILED", "the database server refused the connection", { retryable: true });
const REFUSED_WITH_TEXT = new DriverError("CONNECT_FAILED", "the database server refused the connection", {
  retryable: true,
  dbMessage: "Host '10.0.0.5' is blocked because of many connection errors",
});
const AUTH = new DriverError("AUTH_FAILED", "access denied for the configured user", {
  dbMessage: "Access denied for user 'app'@'10.0.0.5'",
});

function breaker(logger = recordingLogger()) {
  return new Breaker(
    { threshold: 3, baseDelayMs: 1000, maxDelayMs: 30_000, longDelayMs: 300_000, random: () => 1 },
    logger,
  );
}

describe("Breaker: transient failures", () => {
  test("stays closed below the threshold, then opens and blocks until the retry time", () => {
    const subject = breaker();
    subject.recordFailure(REFUSED, 0);
    subject.recordFailure(REFUSED, 0);
    expect(subject.state).toBe("closed");
    expect(subject.blocked(0)).toBe(false);

    subject.recordFailure(REFUSED, 0);
    expect(subject.state).toBe("open");
    expect(subject.blocked(3999)).toBe(true);
    expect(subject.blocked(4000)).toBe(false);
  });

  test("doubles the delay with each failure, capped at maxDelayMs", () => {
    const subject = breaker();
    const delays = Array.from({ length: 8 }, () => subject.recordFailure(REFUSED, 0));
    expect(delays).toEqual([1000, 2000, 4000, 8000, 16_000, 30_000, 30_000, 30_000]);
  });

  test("applies a jitter between half and the full delay", () => {
    const low = new Breaker(
      { threshold: 1, baseDelayMs: 1000, maxDelayMs: 30_000, longDelayMs: 300_000, random: () => 0 },
      recordingLogger(),
    );
    expect(low.recordFailure(REFUSED, 0)).toBe(500);
  });

  test("a success closes it and resets the count", () => {
    const subject = breaker();
    for (let i = 0; i < 3; i += 1) subject.recordFailure(REFUSED, 0);
    subject.recordSuccess();
    expect(subject.state).toBe("closed");
    expect(subject.failures).toBe(0);
    expect(subject.recordFailure(REFUSED, 0)).toBe(1000);
  });

  test("fails fast with CONNECT_FAILED naming the last code and the next attempt, never a value", () => {
    const subject = breaker();
    for (let i = 0; i < 3; i += 1) subject.recordFailure(REFUSED_WITH_TEXT, 0);
    const error = subject.error(1000);
    expect(error.code).toBe("CONNECT_FAILED");
    expect(error.message).toContain("(last: CONNECT_FAILED)");
    expect(error.message).toContain("next attempt in");
    expect(error.details.retryable).toBe(true);
    // toEnvelope, not the error itself: JSON.stringify skips the non-enumerable message.
    expect(JSON.stringify(error.toEnvelope())).not.toContain("10.0.0.5");
  });

  test("after a permanent failure, fails fast with that failure's code and message, not retryable", () => {
    const subject = breaker();
    subject.recordFailure(AUTH, 0);
    const error = subject.error(10_000);
    expect(error.code).toBe("AUTH_FAILED");
    expect(error.message).toContain("access denied for the configured user");
    expect(error.message).toContain("290 s");
    expect(error.details.retryable).toBe(false);
    expect(JSON.stringify(error.toEnvelope())).not.toContain("10.0.0.5");
  });
});

describe("Breaker: permanent failures", () => {
  test.each([
    "AUTH_FAILED",
    "AUTH_UNSUPPORTED",
    "TLS_REQUIRED",
    "TLS_UNAVAILABLE",
    "TLS_CERT_INVALID",
    "CONFIG_INVALID",
  ] as const)("%s opens at once with the long delay", (code) => {
    const subject = breaker();
    const delay = subject.recordFailure(new DriverError(code, "x"), 0);
    expect(subject.state).toBe("open");
    expect(subject.permanent).toBe(true);
    expect(delay).toBe(300_000);
  });
});

describe("Breaker: logging", () => {
  test("logs once when it opens and once when it closes again, without the server text", () => {
    const logger = recordingLogger();
    const subject = breaker(logger);
    for (let i = 0; i < 5; i += 1) subject.recordFailure(AUTH, 0);
    subject.recordSuccess();
    subject.recordSuccess();

    expect(logger.lines).toHaveLength(2);
    expect(logger.lines[0]).toContain("AUTH_FAILED: access denied for the configured user");
    expect(logger.lines[0]).toContain("300 s");
    expect(logger.lines[1]).toContain("restored");
    expect(logger.lines.join("\n")).not.toContain("10.0.0.5");
  });

  test("an AUTH_UNSUPPORTED failure is explained once, not in a reconnection loop", () => {
    const logger = recordingLogger();
    const subject = breaker(logger);
    const unsupported = new DriverError("AUTH_UNSUPPORTED", "use sslmode=verify-ca with sslrootcert");
    for (let i = 0; i < 4; i += 1) subject.recordFailure(unsupported, i * 400_000);
    expect(logger.lines).toHaveLength(1);
    expect(logger.lines[0]).toContain("sslmode=verify-ca");
  });
});

describe("Breaker: a refusal that depends on the server state (A-07)", () => {
  const EMPTY_CACHE = new DriverError("AUTH_UNSUPPORTED", "the server has no cached credential", { retryable: true });

  test("a retryable AUTH_UNSUPPORTED (empty caching_sha2 cache) is not permanent", () => {
    expect(isPermanentFailure(EMPTY_CACHE)).toBe(false);
    expect(isPermanentFailure(new DriverError("AUTH_UNSUPPORTED", "plugin"))).toBe(true);
  });

  test("it follows the doubling backoff, capped at serverStateDelayMs (120 s), not the long delay (G2)", () => {
    // Each refused attempt drops the connection during authentication, which a server with
    // its host cache on may count toward max_connect_errors: 30 s would block the host in
    // about 50 minutes, 120 s keeps it beyond 3 hours while the cache stays empty.
    const subject = new Breaker({ ...DEFAULT_BREAKER_SETTINGS, random: () => 1 }, recordingLogger());
    const delays = Array.from({ length: 10 }, (_, i) => subject.recordFailure(EMPTY_CACHE, i));
    expect(subject.permanent).toBe(false);
    expect(Math.max(...delays)).toBe(120_000);
    expect(subject.state).toBe("open");
  });

  test("an ordinary transient failure keeps the 30 s cap", () => {
    const subject = breaker();
    const delays = Array.from({ length: 10 }, (_, i) => subject.recordFailure(REFUSED, i));
    expect(Math.max(...delays)).toBe(30_000);
  });

  test("while open, the fail-fast error is retryable CONNECT_FAILED naming the last code", () => {
    const subject = breaker();
    for (let i = 0; i < 3; i += 1) subject.recordFailure(EMPTY_CACHE, 0);
    const error = subject.error(0);
    expect(error.code).toBe("CONNECT_FAILED");
    expect(error.details.retryable).toBe(true);
    expect(error.message).toContain("AUTH_UNSUPPORTED");
  });
});
