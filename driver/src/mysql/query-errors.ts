// driver/src/mysql/query-errors.ts
// Server errors of a query → stable codes (plan §2.4): errno first, SQLSTATE class next,
// DB_ERROR otherwise. The server text (it may hold values) only goes to dbMessage; the
// message names the code, the constraint when there is one, and the errno.
// Verified on MySQL 8.4 and MariaDB 10.4/11.4: CHECK is 3819 on MySQL and 4025 on MariaDB;
// NOWAIT is 3572 on MySQL, 1205 on MariaDB.

import { DriverError, type ErrorCode } from "../protocol/envelope";
import type { ServerError } from "./err-packet";

type Mapping = { readonly code: ErrorCode; readonly text: string };

const ERRNO_GROUPS: ReadonlyArray<readonly [Mapping, readonly number[]]> = [
  [{ code: "UNIQUE_VIOLATION", text: "duplicate value" }, [1062, 1586, 1557, 1022]],
  [{ code: "FOREIGN_KEY_VIOLATION", text: "foreign key violation" }, [1451, 1452, 1216, 1217]],
  [{ code: "NOT_NULL_VIOLATION", text: "missing value for a NOT NULL column" }, [1048, 1364, 1263]],
  [{ code: "CHECK_VIOLATION", text: "check constraint violated" }, [3819, 4025]],
  [{ code: "DATA_TOO_LONG", text: "value too long for its column" }, [1406]],
  [{ code: "OUT_OF_RANGE", text: "value out of range for its column" }, [1264, 1690, 1416]],
  [
    { code: "INVALID_VALUE", text: "invalid value for its type" },
    [1366, 1292, 1265, 1411, 1367, 1210, 1365, 3140, 3141, 3146, 1525, 4078],
  ],
  [{ code: "DEADLOCK", text: "deadlock: the transaction was rolled back" }, [1213]],
  [{ code: "LOCK_TIMEOUT", text: "lock not acquired in time" }, [1205, 3572]],
  [{ code: "SERIALIZATION_FAILURE", text: "the row changed since it was read" }, [1020]],
  [{ code: "SYNTAX_ERROR", text: "SQL syntax error" }, [1064, 1149, 1136, 1222]],
  [{ code: "UNDEFINED_TABLE", text: "unknown table" }, [1146, 1051, 1109]],
  [{ code: "UNDEFINED_COLUMN", text: "unknown column" }, [1054, 1091]],
  [{ code: "DUPLICATE_OBJECT", text: "object already exists" }, [1050, 1060, 1061, 1007, 1826, 3822]],
  [{ code: "PERMISSION_DENIED", text: "permission denied" }, [1142, 1143, 1044, 1045, 1227, 1370, 1095]],
  [{ code: "QUERY_TIMEOUT", text: "the server interrupted the query" }, [1317, 3024, 1969]],
  [{ code: "STATEMENT_UNSUPPORTED", text: "statement not supported by the driver" }, [1295, 1312]],
];

const BY_ERRNO: ReadonlyMap<number, Mapping> = new Map(
  ERRNO_GROUPS.flatMap(([mapping, errnos]) => errnos.map((errno) => [errno, mapping] as const)),
);

const BY_SQLSTATE: ReadonlyArray<readonly [RegExp, ErrorCode]> = [
  [/^42S02$/, "UNDEFINED_TABLE"],
  [/^42S22$/, "UNDEFINED_COLUMN"],
  [/^42S(01|21)$/, "DUPLICATE_OBJECT"],
  [/^22001$/, "DATA_TOO_LONG"],
  [/^22003$/, "OUT_OF_RANGE"],
  [/^22/, "INVALID_VALUE"],
  [/^40001$/, "DEADLOCK"],
  [/^70100$/, "QUERY_TIMEOUT"],
];

const RETRYABLE: ReadonlySet<ErrorCode> = new Set([
  "DEADLOCK",
  "LOCK_TIMEOUT",
  "SERIALIZATION_FAILURE",
  "QUERY_TIMEOUT",
]);

function mappingFor(error: ServerError): Mapping {
  const byErrno = BY_ERRNO.get(error.errno);
  if (byErrno !== undefined) return byErrno;
  const state = error.sqlState ?? "";
  const match = BY_SQLSTATE.find(([pattern]) => pattern.test(state));
  if (match !== undefined) return { code: match[1], text: match[1].toLowerCase().replaceAll("_", " ") };
  return { code: "DB_ERROR", text: "database error" };
}

// ─── Constraint names ───

const CONSTRAINT_PATTERNS: ReadonlyArray<readonly [ErrorCode, RegExp]> = [
  ["UNIQUE_VIOLATION", /for key '([^']+)'$/],
  ["FOREIGN_KEY_VIOLATION", /CONSTRAINT `([^`]+)` FOREIGN KEY/],
  ["CHECK_VIOLATION", /^Check constraint '([^']+)' is violated/],
  ["CHECK_VIOLATION", /^CONSTRAINT `([^`]+)` failed/],
];

/**
 * MySQL 8.0.19+ writes a duplicate key as `table.key`, MariaDB as `key`: the table qualifier
 * is dropped so that both servers give the same name.
 */
function unqualified(code: ErrorCode, name: string): string {
  return code === "UNIQUE_VIOLATION" ? name.slice(name.lastIndexOf(".") + 1) : name;
}

/** A constraint name is schema, never a value; read from the English server text only. */
function constraintOf(code: ErrorCode, message: string): string | undefined {
  for (const [patternCode, pattern] of CONSTRAINT_PATTERNS) {
    if (patternCode !== code) continue;
    const name = pattern.exec(message)?.[1];
    if (name !== undefined) return unqualified(code, name);
  }
  return undefined;
}

export function queryError(error: ServerError): DriverError {
  const mapping = mappingFor(error);
  const constraint = constraintOf(mapping.code, error.message);
  const onConstraint = constraint === undefined ? "" : ` on constraint ${constraint}`;
  return new DriverError(mapping.code, `${mapping.text}${onConstraint} (server error ${error.errno})`, {
    dbCode: error.errno,
    dbMessage: error.message,
    retryable: RETRYABLE.has(mapping.code),
    ...(error.sqlState === null ? {} : { sqlState: error.sqlState }),
    ...(constraint === undefined ? {} : { constraint }),
  });
}
