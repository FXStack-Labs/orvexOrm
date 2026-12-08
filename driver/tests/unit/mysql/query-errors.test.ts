// driver/tests/unit/mysql/query-errors.test.ts
// Server errors of a query mapped to stable codes (plan §2.4); the message never holds values.

import { describe, expect, test } from "bun:test";
import { queryError } from "../../../src/mysql/query-errors";

const SECRET = "secret-value@example.com";

describe("queryError: errno mapping", () => {
  test.each([
    [1062, "23000", "UNIQUE_VIOLATION", false],
    [1586, "23000", "UNIQUE_VIOLATION", false],
    [1451, "23000", "FOREIGN_KEY_VIOLATION", false],
    [1452, "23000", "FOREIGN_KEY_VIOLATION", false],
    [1048, "23000", "NOT_NULL_VIOLATION", false],
    [1364, "HY000", "NOT_NULL_VIOLATION", false],
    [3819, "HY000", "CHECK_VIOLATION", false],
    [4025, "23000", "CHECK_VIOLATION", false],
    [1406, "22001", "DATA_TOO_LONG", false],
    [1264, "22003", "OUT_OF_RANGE", false],
    [1690, "22003", "OUT_OF_RANGE", false],
    // Invalid geometry: the server classes it 22003, as a number out of range.
    [1416, "22003", "OUT_OF_RANGE", false],
    [1366, "HY000", "INVALID_VALUE", false],
    [1292, "22007", "INVALID_VALUE", false],
    [1210, "HY000", "INVALID_VALUE", false],
    [3140, "22032", "INVALID_VALUE", false],
    [1213, "40001", "DEADLOCK", true],
    [1205, "HY000", "LOCK_TIMEOUT", true],
    [3572, "HY000", "LOCK_TIMEOUT", true],
    [1020, "HY000", "SERIALIZATION_FAILURE", true],
    [1064, "42000", "SYNTAX_ERROR", false],
    [1146, "42S02", "UNDEFINED_TABLE", false],
    [1054, "42S22", "UNDEFINED_COLUMN", false],
    [1050, "42S01", "DUPLICATE_OBJECT", false],
    [1060, "42S21", "DUPLICATE_OBJECT", false],
    [1061, "42000", "DUPLICATE_OBJECT", false],
    [1142, "42000", "PERMISSION_DENIED", false],
    [1317, "70100", "QUERY_TIMEOUT", true],
    [3024, "HY000", "QUERY_TIMEOUT", true],
    [1969, "70100", "QUERY_TIMEOUT", true],
    [1295, "HY000", "STATEMENT_UNSUPPORTED", false],
    [1312, "0A000", "STATEMENT_UNSUPPORTED", false],
    [1105, "HY000", "DB_ERROR", false],
  ])("errno %d (%s) → %s", (errno, sqlState, code, retryable) => {
    const error = queryError({ errno, sqlState, message: `text with '${SECRET}'` });
    expect(error.code).toBe(code as never);
    expect(error.details).toMatchObject({ dbCode: errno, sqlState, dbMessage: `text with '${SECRET}'`, retryable });
    expect(error.message).not.toContain(SECRET);
    expect(error.message).toContain(`server error ${errno}`);
  });
});

describe("queryError: SQLSTATE fallback", () => {
  test.each([
    ["42S02", "UNDEFINED_TABLE"],
    ["42S22", "UNDEFINED_COLUMN"],
    ["22001", "DATA_TOO_LONG"],
    ["22003", "OUT_OF_RANGE"],
    ["22012", "INVALID_VALUE"],
    ["40001", "DEADLOCK"],
    ["HY000", "DB_ERROR"],
  ])("unknown errno with %s → %s", (sqlState, code) => {
    expect(queryError({ errno: 9999, sqlState, message: "" }).code).toBe(code as never);
  });

  test("no SQL state at all → DB_ERROR", () => {
    const error = queryError({ errno: 9999, sqlState: null, message: "" });
    expect(error.code).toBe("DB_ERROR");
    expect(error.details.sqlState).toBeUndefined();
  });
});

describe("queryError: constraint names", () => {
  test.each([
    // MySQL 8.0.19+ qualifies the key with its table, MariaDB does not: same name on both.
    [1062, "Duplicate entry 'a@b' for key 'users.users_email_unique'", "users_email_unique"],
    [1062, "Duplicate entry 'a@b' for key 'users_email_unique'", "users_email_unique"],
    [1062, "Duplicate entry '1' for key 'users.PRIMARY'", "PRIMARY"],
    [1062, "Duplicate entry '1' for key 'PRIMARY'", "PRIMARY"],
    [1062, "Duplicate entry 'x' for key 'it's' for key 'email'", "email"],
    [
      1452,
      "Cannot add or update a child row: a foreign key constraint fails (`db`.`posts`, CONSTRAINT `posts_user_fk` FOREIGN KEY (`user_id`) REFERENCES `users` (`id`))",
      "posts_user_fk",
    ],
    [3819, "Check constraint 'positive_money' is violated.", "positive_money"],
    [4025, "CONSTRAINT `positive_money` failed for `db`.`users`", "positive_money"],
  ])("errno %d: %s", (errno, message, constraint) => {
    const error = queryError({ errno, sqlState: "23000", message });
    expect(error.details.constraint).toBe(constraint);
    expect(error.message).toContain(constraint);
  });

  test("no recognizable name: no constraint field", () => {
    expect(
      queryError({ errno: 1062, sqlState: "23000", message: "localized text" }).details.constraint,
    ).toBeUndefined();
  });
});
