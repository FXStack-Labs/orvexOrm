// driver/tests/unit/statement-guard.test.ts
// A pooled connection is shared by every resource (ADR 0006): statements that would keep
// a transaction or a lock open are refused, and statements that change the session make
// the pool drop the connection after use.

import { describe, expect, test } from "bun:test";
import { DriverError } from "../../src/protocol/envelope";
import { codeReadings } from "../../src/statement-code";
import { altersSession, assertPoolSafe, leadingKeyword, mayCallSessionFunction } from "../../src/statement-guard";
import { checkScaling } from "../support/scaling";

/** Small enough that a quadratic regression fails on its ratio well before Bun's 5 s timeout. */
const LINEAR_CHECK_SIZE = 4096;

function codeOf(run: () => unknown): string {
  try {
    run();
  } catch (error) {
    return error instanceof DriverError ? error.code : "not a DriverError";
  }
  return "no error";
}

describe("leadingKeyword", () => {
  test.each([
    ["  SELECT 1", "select"],
    ["/* a */ -- b\n# c\nStart transaction", "start"],
    ["(SELECT 1)", ""],
    ["", ""],
  ])("%p → %p", (sql, keyword) => {
    expect(leadingKeyword(sql)).toBe(keyword);
  });
});

describe("assertPoolSafe", () => {
  test.each([
    "START TRANSACTION",
    "begin",
    "BEGIN WORK",
    "Commit",
    "ROLLBACK",
    "SAVEPOINT s1",
    "RELEASE SAVEPOINT s1",
    "XA START 'x'",
    "LOCK TABLES t WRITE",
    "UNLOCK TABLES",
    "/* hidden */ START TRANSACTION",
    "END",
    "ABORT",
    "LOCK TABLE t IN ACCESS EXCLUSIVE MODE",
    "PREPARE TRANSACTION 'x'",
    "FLUSH TABLES WITH READ LOCK",
    "flush tables orvex_t with  read\nlock",
    "FLUSH TABLES orvex_t FOR EXPORT",
    "/*!40101 FLUSH */ TABLES WITH READ LOCK",
    "BACKUP STAGE START",
    "BACKUP LOCK orvex_t",
    "/* x */ backup unlock",
  ])("refuses %p with STATEMENT_UNSUPPORTED", (sql) => {
    expect(codeOf(() => assertPoolSafe(sql))).toBe("STATEMENT_UNSUPPORTED");
  });

  test.each([
    "SELECT 'BEGIN'",
    "UPDATE t SET `lock` = 1",
    "INSERT INTO commits (id) VALUES (?)",
    "WITH x AS (SELECT 1) SELECT * FROM x",
    "FLUSH PRIVILEGES",
    "FLUSH TABLES orvex_t",
    "SELECT * FROM backups",
  ])("accepts %p", (sql) => {
    expect(() => assertPoolSafe(sql)).not.toThrow();
  });

  test("the message names no value and points to batch", () => {
    let message = "no error";
    try {
      assertPoolSafe("LOCK TABLES secret_table WRITE");
    } catch (error) {
      message = (error as DriverError).message;
    }
    expect(message).toContain("batch");
    expect(message).not.toContain("secret_table");
  });
});

describe("altersSession", () => {
  test.each([
    "SET @a = 1",
    "set names latin1",
    "SET SESSION sql_mode = ''",
    "USE other_db",
    "CREATE TEMPORARY TABLE tmp (id INT)",
    "CREATE OR REPLACE TEMPORARY TABLE t (id INT)",
    "HANDLER t OPEN",
    "PREPARE s FROM 'SELECT 1'",
    "SELECT GET_LOCK('job', 10)",
    "DO get_lock ( 'job' , 0 )",
    "CREATE TEMP TABLE tmp (id int)",
    "CREATE GLOBAL TEMPORARY TABLE tmp (id int)",
    "CREATE LOCAL TEMP TABLE tmp (id int)",
    "SELECT pg_advisory_lock(1)",
    "SELECT pg_try_advisory_lock_shared(1)",
    "SELECT set_config('search_path', 'x', false)",
    "RESET search_path",
    "DISCARD ALL",
    "LISTEN chan",
    "DECLARE c CURSOR WITH HOLD FOR SELECT 1",
    "SELECT @leak := 'x'",
    "SELECT @`leak` := 1",
    "SELECT 1 INTO @leak",
    "SELECT a, b FROM t INTO @x, @y",
    "SELECT 1 INTO\n  @leak",
  ])("%p changes the session", (sql) => {
    expect(altersSession(sql)).toBe(true);
  });

  test.each([
    "SELECT 1",
    "INSERT INTO t (a) VALUES (?)",
    "CREATE TABLE t (id INT)",
    "UPDATE t SET target = 1",
    "SELECT pg_advisory_xact_lock(1)",
    "SELECT @@version",
    "CREATE OR REPLACE TABLE t (id INT)",
  ])("%p does not", (sql) => {
    expect(altersSession(sql)).toBe(false);
  });
});

describe("comments read the way each server reads them", () => {
  test.each([
    // PostgreSQL nests block comments: the statement starts after the outer "*/".
    "/* /* */ */ BEGIN",
    "/* /* */ */ COMMIT",
    "/* a /* b /* c */ */ */ ROLLBACK",
    // MySQL does not: the comment ends at the first "*/".
    "/* /* */ BEGIN /* */",
    // MySQL executable comments run their content.
    "/*! BEGIN */",
    "/*!40101 START TRANSACTION */",
    "/*M!100000 LOCK TABLES t WRITE */",
    // PostgreSQL ends a -- comment at a carriage return too.
    "-- note\rBEGIN",
  ])("refuses %p", (sql) => {
    expect(codeOf(() => assertPoolSafe(sql))).toBe("STATEMENT_UNSUPPORTED");
  });

  test.each([
    "/* /* */ */ SET ROLE admin",
    "/* /* */ */ SET search_path = evil",
    "/*!40101 SET NAMES utf8 */",
    "-- x\rSET search_path = evil",
  ])("%p changes the session", (sql) => {
    expect(altersSession(sql)).toBe(true);
  });

  test("an ordinary comment before a SELECT changes nothing", () => {
    expect(altersSession("/* a */ /* b /* c */ */ SELECT 1")).toBe(false);
    expect(() => assertPoolSafe("/* a */ -- b\r\nSELECT 1")).not.toThrow();
  });
});

describe("PostgreSQL session state outside SET", () => {
  test.each([
    "SELECT * INTO TEMP t FROM x",
    "SELECT a INTO TEMPORARY TABLE t FROM x",
    "select 1 into local temp t",
    "DO $$ BEGIN EXECUTE 'SET search_path = x'; END $$",
    "CALL refresh_all()",
  ])("%p changes the session", (sql) => {
    expect(altersSession(sql)).toBe(true);
  });

  test("SELECT INTO a regular table does not", () => {
    expect(altersSession("SELECT * INTO archive FROM x")).toBe(false);
  });
});

describe("named locks hidden by comments or quoted names (A-15)", () => {
  test.each([
    "SELECT GET_LOCK/**/('job', 10)",
    'SELECT "pg_advisory_lock"(42)',
    "SELECT pg_advisory_lock /* x */ (1)",
    "SELECT `get_lock`('job', 0)",
    'SELECT pg_catalog."pg_try_advisory_lock" /* a */ -- b\n (1)',
    "SELECT pg_advisory_lock -- comment\n(7)",
    "SELECT '--', pg_advisory_lock /**/ (1)",
    "SELECT * INTO/**/TEMP t FROM x",
  ])("%p changes the session", (sql) => {
    expect(altersSession(sql)).toBe(true);
  });

  test.each(["SELECT 'get_lock' AS name", 'SELECT "pg_advisory_lock" FROM t', "SELECT 1 /* get_lock */"])(
    "%p does not",
    (sql) => {
      expect(altersSession(sql)).toBe(false);
    },
  );
});

describe("named locks hidden by literals, executable comments or escaped names (G2)", () => {
  test.each([
    // A block-comment opener inside a string literal must not swallow the call.
    "SELECT '/*', pg_advisory_lock/**/(1)",
    "SELECT '/*' AS a, GET_LOCK/**/('x', 1)",
    "SELECT \"/*\" AS a, GET_LOCK/**/('x', 1)",
    "SELECT E'\\'/*', pg_advisory_lock/**/(1)",
    "SELECT $$/*$$, pg_advisory_lock/**/(1)",
    "SELECT $t$ /* $t$, pg_advisory_lock/**/(1)",
    // PostgreSQL nests block comments.
    "SELECT pg_advisory_lock/* /* */ */(1)",
    // MySQL and MariaDB run the content of an executable comment.
    "SELECT /*!GET_LOCK*/('l', 0)",
    "SELECT /*M!GET_LOCK*/('l', 0)",
    "SELECT /*!50700GET_LOCK*/('l', 0)",
    "SELECT /*!pg_advisory_lock*/(1)",
    // PostgreSQL Unicode-escaped identifiers.
    'SELECT U&"pg_\\0061dvisory_lock"(42)',
    'SELECT u&"pg_advisory\\005flock"(1)',
    'SELECT U&"pg_\\+000061dvisory_lock"(1)',
    "SELECT U&\"pg_!0061dvisory_lock\" UESCAPE '!'(1)",
    // The name only appears once decoded or once its quotes are gone.
    'SELECT U&"pg_advisory_\\006Cock"(1)',
    "SELECT U&\"set_\\0063onfig\"('a', 'b', false)",
    "SELECT '/*', get_lo`ck`/**/('x', 1)",
    'SELECT "get_lo""ck"(1)',
    "SELECT get_lo`ck`(1)",
  ])("%p changes the session", (sql) => {
    expect(altersSession(sql)).toBe(true);
  });

  test.each(['SELECT U&"d\\0061ta" FROM t', "SELECT 1--1, 2"])("%p does not", (sql) => {
    expect(altersSession(sql)).toBe(false);
  });
});

describe("the code readings are skipped only when none of them could match (long INSERT)", () => {
  /** Pieces that the lexings unquote, unwrap, decode or blank. */
  const PIECES = [
    "get_lo",
    "ck",
    "lo",
    "LOCK",
    "pg_advisory_",
    "set_con",
    "fig",
    "te",
    "mp",
    "into ",
    "INTO ",
    "temp",
    '"',
    "`",
    '""',
    "``",
    "'",
    "/*",
    "*/",
    "/*!",
    "/*M!50700",
    "--",
    "-- ",
    "#",
    "\n",
    "\r",
    "$$",
    "$t$",
    'U&"',
    'u&"',
    "\\006C",
    "\\0063",
    "\\+00006C",
    " UESCAPE '!'",
    "!006C",
    "E'",
    "\\",
    "(1)",
    " ",
    "x",
  ];
  const RUNS = 20_000;
  const MAX_PIECES = 10;
  const HINT = /lock|set_config|temp/i;

  /** Mulberry32: a fixed sequence, so a failure always replays. */
  function generator(seed: number): () => number {
    let state = seed;
    return () => {
      state = (state + 0x6d2b79f5) | 0;
      let t = Math.imul(state ^ (state >>> 15), 1 | state);
      t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
  }

  test("a statement whose code readings could name a lock, set_config or a temporary table is never skipped", () => {
    const next = generator(1);
    const pick = () => PIECES[Math.floor(next() * PIECES.length)] as string;
    const missed: string[] = [];
    for (let run = 0; run < RUNS; run += 1) {
      const sql = Array.from({ length: 1 + Math.floor(next() * MAX_PIECES) }, pick).join("");
      if (!mayCallSessionFunction(sql) && codeReadings(sql).some((text) => HINT.test(text))) missed.push(sql);
    }
    expect(missed).toEqual([]);
  });

  test("a long INSERT naming none of them skips the code readings", () => {
    const rows = Array.from({ length: 1000 }, (_, row) => `(${row}, 'name ${row}', "it's")`).join(", ");
    expect(mayCallSessionFunction(`INSERT INTO players (id, name, note) VALUES ${rows}`)).toBe(false);
    expect(mayCallSessionFunction('SELECT "get_lo""ck"(1)')).toBe(true);
    expect(mayCallSessionFunction('SELECT U&"x"')).toBe(true);
  });
});

describe("the quick readings stay linear on hostile comment openers", () => {
  test.each([
    ["block-comment openers never closed", (n: number) => `SELECT 1 ${"x/*".repeat(n)}`],
    ["an opener closed once at the end", (n: number) => `SELECT 1 ${"x/*".repeat(n)}*/`],
  ])("%s", (_label, build) => {
    const result = checkScaling(build, (sql) => altersSession(sql), LINEAR_CHECK_SIZE);
    expect(result.ok ? "linear" : result.detail).toBe("linear");
  });

  test.each([
    ["SELECT GET_LOCK/* a */('x', 1) /* never closed", true],
    ["SELECT GET_/* a */LOCK('x', 1)", false],
    ["SELECT 1 /* a */ /* b", false],
  ])("%p changes the session: %p", (sql, alters) => {
    expect(altersSession(sql)).toBe(alters);
  });
});
