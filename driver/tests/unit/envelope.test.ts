// driver/tests/unit/envelope.test.ts

import { describe, expect, test } from "bun:test";
import { DriverError, ERROR_CODES, fail, isErrorCode, ok } from "../../src/protocol/envelope";

describe("ok", () => {
  test("wraps a value in a success envelope", () => {
    expect(ok({ latencyMs: 0 })).toEqual({ ok: true, value: { latencyMs: 0 } });
  });
});

describe("fail", () => {
  test("builds a failure envelope that is not retryable by default", () => {
    expect(fail("PARAMS_INVALID", "bad params")).toEqual({
      ok: false,
      error: { code: "PARAMS_INVALID", message: "bad params", retryable: false },
    });
  });

  test("keeps the optional error details", () => {
    const envelope = fail("UNIQUE_VIOLATION", "duplicate value on constraint users_email_key", {
      retryable: false,
      sqlState: "23505",
      constraint: "users_email_key",
      index: 2,
    });

    expect(envelope.error).toEqual({
      code: "UNIQUE_VIOLATION",
      message: "duplicate value on constraint users_email_key",
      retryable: false,
      sqlState: "23505",
      constraint: "users_email_key",
      index: 2,
    });
  });

  test("lets the details mark an error as retryable", () => {
    expect(fail("DEADLOCK", "deadlock detected", { retryable: true }).error.retryable).toBe(true);
  });
});

describe("ERROR_CODES", () => {
  test("lists every stable code of the bridge contract exactly once", () => {
    expect(new Set(ERROR_CODES).size).toBe(ERROR_CODES.length);
    expect(ERROR_CODES.length).toBe(42);
    for (const code of ["RUNTIME_UNSUPPORTED", "PARAMS_INVALID", "COMMIT_UNKNOWN", "DB_ERROR", "INTERNAL_ERROR"]) {
      expect<readonly string[]>(ERROR_CODES).toContain(code);
    }
  });

  test("does not contain the Lua-only codes", () => {
    for (const code of ["DRIVER_UNRESPONSIVE", "DRIVER_NOT_LOADED", "THREAD_REQUIRED"]) {
      expect(isErrorCode(code)).toBe(false);
    }
  });
});

describe("DriverError", () => {
  test("carries a code, a message and details", () => {
    const error = new DriverError("PARAMS_INVALID", "params[2] is a nested table", { index: 2 });

    expect(error).toBeInstanceOf(Error);
    expect(error.code).toBe("PARAMS_INVALID");
    expect(error.message).toBe("params[2] is a nested table");
    expect(error.details).toEqual({ index: 2 });
  });

  test("converts to a failure envelope", () => {
    const error = new DriverError("POOL_BUSY", "pool queue is full", { retryable: true });

    expect(error.toEnvelope()).toEqual({
      ok: false,
      error: { code: "POOL_BUSY", message: "pool queue is full", retryable: true },
    });
  });
});
