// driver/tests/unit/postgres/errors.test.ts
// ErrorResponse fields → stable codes (plan §2.4): SQLSTATE first, class next, DB_ERROR
// otherwise. The detail field (D) is never kept; the message holds no value.

import { describe, expect, test } from "bun:test";
import { connectError, parseNotice, serverError } from "../../../src/postgres/errors";

function fields(entries: Record<string, string>): Buffer {
  const parts = Object.entries(entries).map(([key, value]) => `${key}${value}\0`);
  return Buffer.from(`${parts.join("")}\0`, "utf8");
}

function errorFor(code: string, extra: Record<string, string> = {}) {
  return serverError(parseNotice(fields({ S: "ERREUR", V: "ERROR", C: code, M: "server text 42", ...extra })));
}

describe("parseNotice", () => {
  test("reads the non-localized severity, the SQLSTATE, the message and the constraint", () => {
    const notice = parseNotice(
      fields({ S: "ERREUR", V: "ERROR", C: "23505", M: "dup", n: "users_email_key", D: "Key (email)=(a@b)" }),
    );
    expect(notice).toEqual({ severity: "ERROR", code: "23505", message: "dup", constraint: "users_email_key" });
  });

  test("falls back to the localized severity on servers older than 9.6", () => {
    expect(parseNotice(fields({ S: "WARNING", C: "01000", M: "x" })).severity).toBe("WARNING");
  });
});

describe("serverError", () => {
  const cases: ReadonlyArray<readonly [string, string]> = [
    ["23505", "UNIQUE_VIOLATION"],
    ["23503", "FOREIGN_KEY_VIOLATION"],
    ["23502", "NOT_NULL_VIOLATION"],
    ["23514", "CHECK_VIOLATION"],
    ["22001", "DATA_TOO_LONG"],
    ["22003", "OUT_OF_RANGE"],
    ["22P02", "INVALID_VALUE"],
    ["22007", "INVALID_VALUE"],
    ["40P01", "DEADLOCK"],
    ["40001", "SERIALIZATION_FAILURE"],
    ["55P03", "LOCK_TIMEOUT"],
    ["57014", "QUERY_TIMEOUT"],
    ["42601", "SYNTAX_ERROR"],
    ["42P18", "SYNTAX_ERROR"],
    ["42883", "SYNTAX_ERROR"],
    ["42804", "SYNTAX_ERROR"],
    ["42P01", "UNDEFINED_TABLE"],
    ["42703", "UNDEFINED_COLUMN"],
    ["42P07", "DUPLICATE_OBJECT"],
    ["42710", "DUPLICATE_OBJECT"],
    ["42701", "DUPLICATE_OBJECT"],
    ["42501", "PERMISSION_DENIED"],
    ["25P02", "TX_ABORTED"],
    ["0A000", "STATEMENT_UNSUPPORTED"],
    ["57P01", "CONNECTION_LOST"],
    ["08006", "CONNECTION_LOST"],
    ["2BP01", "DB_ERROR"],
  ];

  test.each(cases)("%s → %s", (sqlState, code) => {
    expect(errorFor(sqlState).code as string).toBe(code);
  });

  test("keeps the SQLSTATE and the server text apart from the message", () => {
    const error = errorFor("23505", { n: "users_email_key" });
    expect(error.message).toBe("duplicate value on constraint users_email_key (SQLSTATE 23505)");
    expect(error.details).toMatchObject({
      sqlState: "23505",
      dbMessage: "server text 42",
      constraint: "users_email_key",
    });
    expect(error.message).not.toContain("42 ");
    expect(error.details.dbCode).toBeUndefined();
  });

  test("never carries the detail field", () => {
    const error = errorFor("23505", { D: "Key (email)=(secret@x)" });
    expect(JSON.stringify(error.details)).not.toContain("secret@x");
  });

  test("retryable for deadlock, serialization failure, lock and query timeouts", () => {
    expect(errorFor("40P01").details.retryable).toBe(true);
    expect(errorFor("40001").details.retryable).toBe(true);
    expect(errorFor("55P03").details.retryable).toBe(true);
    expect(errorFor("57014").details.retryable).toBe(true);
    expect(errorFor("23505").details.retryable).toBe(false);
  });

  test("42P18 tells how to give the parameter a type", () => {
    expect(errorFor("42P18").message).toContain("CAST(? AS");
  });

  test("a FATAL error is a lost connection", () => {
    const error = serverError(parseNotice(fields({ V: "FATAL", C: "XX000", M: "boom" })));
    expect(error.code).toBe("CONNECTION_LOST");
  });
});

describe("connectError", () => {
  test("wrong password or no matching pg_hba line → AUTH_FAILED, without the server text in the message", () => {
    for (const code of ["28P01", "28000"]) {
      const error = connectError(
        parseNotice(fields({ V: "FATAL", C: code, M: 'password authentication failed for user "app"' })),
      );
      expect(error.code).toBe("AUTH_FAILED");
      expect(error.message).not.toContain('"app"');
    }
  });

  test("unknown database → CONNECT_FAILED, not retryable", () => {
    const error = connectError(parseNotice(fields({ V: "FATAL", C: "3D000", M: "x" })));
    expect(error.code).toBe("CONNECT_FAILED");
    expect(error.details.retryable).toBe(false);
  });

  test("too many connections or server starting → CONNECT_FAILED, retryable", () => {
    for (const code of ["53300", "57P03"]) {
      const error = connectError(parseNotice(fields({ V: "FATAL", C: code, M: "x" })));
      expect(error).toMatchObject({ code: "CONNECT_FAILED", details: { retryable: true } });
    }
  });
});
