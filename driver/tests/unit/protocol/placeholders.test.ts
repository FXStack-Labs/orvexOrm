// driver/tests/unit/protocol/placeholders.test.ts
// "?" → "$n" for PostgreSQL (ADR 0009): strings, quoted identifiers, dollar quotes and
// comments are skipped, "??" is a literal "?", and the count must match n.

import { describe, expect, test } from "bun:test";
import { DriverError } from "../../../src/protocol/envelope";
import { PlaceholderRewriter, rewritePlaceholders } from "../../../src/protocol/placeholders";

function errorOf(run: () => unknown): DriverError {
  try {
    run();
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a DriverError");
}

const CASES: ReadonlyArray<readonly [string, string, number, string]> = [
  ["no placeholder", "SELECT 1", 0, "SELECT 1"],
  ["one placeholder", "SELECT * FROM t WHERE id = ?", 1, "SELECT * FROM t WHERE id = $1"],
  ["numbered in order", "INSERT INTO t (a, b, c) VALUES (?, ?, ?)", 3, "INSERT INTO t (a, b, c) VALUES ($1, $2, $3)"],
  ["no spaces", "SELECT ?+?", 2, "SELECT $1+$2"],
  ["string literal", "SELECT '?' , ?", 1, "SELECT '?' , $1"],
  ["doubled quote in a string", "SELECT 'it''s ?', ?", 1, "SELECT 'it''s ?', $1"],
  ["backslash is plain in a standard string", "SELECT 'a\\', ?", 1, "SELECT 'a\\', $1"],
  ["E string with an escaped quote", "SELECT E'a\\'?', ?", 1, "SELECT E'a\\'?', $1"],
  ["lowercase e string", "SELECT e'\\\\?', ?", 1, "SELECT e'\\\\?', $1"],
  ["E string with a doubled quote", "SELECT E'x''?', ?", 1, "SELECT E'x''?', $1"],
  [
    "identifier ending in e is not an E string",
    "SELECT name'?' FROM t WHERE a = ?",
    1,
    "SELECT name'?' FROM t WHERE a = $1",
  ],
  ["U& string", "SELECT U&'d\\0061t?', ?", 1, "SELECT U&'d\\0061t?', $1"],
  ["quoted identifier", 'SELECT "col?" FROM t WHERE x = ?', 1, 'SELECT "col?" FROM t WHERE x = $1'],
  ["doubled quote in an identifier", 'SELECT "a""?" , ?', 1, 'SELECT "a""?" , $1'],
  ["empty dollar quote", "SELECT $$ ? $$, ?", 1, "SELECT $$ ? $$, $1"],
  ["tagged dollar quote", "SELECT $fn$ ? $x$ ? $fn$, ?", 1, "SELECT $fn$ ? $x$ ? $fn$, $1"],
  ["dollar quote holding quotes", 'SELECT $q$ it\'s "?" $q$ || ?', 1, 'SELECT $q$ it\'s "?" $q$ || $1'],
  ["dollar inside an identifier", "SELECT a$b$c FROM t WHERE x = ?", 1, "SELECT a$b$c FROM t WHERE x = $1"],
  ["line comment", "SELECT 1 -- what?\n, ?", 1, "SELECT 1 -- what?\n, $1"],
  ["line comment at the end", "SELECT ? -- ok?", 1, "SELECT $1 -- ok?"],
  ["line comment ended by a carriage return", "SELECT 1 -- what?\r, ?", 1, "SELECT 1 -- what?\r, $1"],
  [
    "?? in SQL already numbered is the ? operator too",
    "SELECT data ?? 'k' FROM t WHERE id = $1",
    1,
    "SELECT data ? 'k' FROM t WHERE id = $1",
  ],
  ["block comment", "SELECT /* ? */ ?", 1, "SELECT /* ? */ $1"],
  ["nested block comments", "SELECT /* a /* ? */ still ? */ ?", 1, "SELECT /* a /* ? */ still ? */ $1"],
  ["?? is a literal ?", "SELECT data ?? 'key' FROM t WHERE id = ?", 1, "SELECT data ? 'key' FROM t WHERE id = $1"],
  [
    "??| operator",
    "SELECT data ??| ARRAY['a'] FROM t WHERE id = ?",
    1,
    "SELECT data ?| ARRAY['a'] FROM t WHERE id = $1",
  ],
  ["??& operator", "SELECT data ??& ?", 1, "SELECT data ?& $1"],
  ["only ??", "SELECT '{}'::jsonb ?? 'a'", 0, "SELECT '{}'::jsonb ? 'a'"],
  ["cast after a placeholder", "SELECT CAST(? AS int), ?::text", 2, "SELECT CAST($1 AS int), $2::text"],
  ["minus minus inside a string", "SELECT '--', ?", 1, "SELECT '--', $1"],
  ["comment opener inside a string", "SELECT '/*', ?", 1, "SELECT '/*', $1"],
  ["already numbered, no ?", "SELECT $1, $2", 2, "SELECT $1, $2"],
  ["already numbered, out of order", "SELECT $2, $1, $2", 2, "SELECT $2, $1, $2"],
  ["unicode around", "SELECT 'é€😀', ? -- ✓", 1, "SELECT 'é€😀', $1 -- ✓"],
  ["unterminated string keeps the rest", "SELECT ?, 'abc ?", 1, "SELECT $1, 'abc ?"],
  ["ten and more", "VALUES (?,?,?,?,?,?,?,?,?,?,?)", 11, "VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)"],
];

describe("rewritePlaceholders", () => {
  test("has at least 30 lexer cases", () => {
    expect(CASES.length).toBeGreaterThanOrEqual(30);
  });

  test.each(CASES)("%s", (_name, sql, count, expected) => {
    expect(rewritePlaceholders(sql, count)).toBe(expected);
  });

  test("a count different from n is PARAMS_INVALID naming both numbers", () => {
    const error = errorOf(() => rewritePlaceholders("SELECT ?, ?", 3));
    expect(error.code).toBe("PARAMS_INVALID");
    expect(error.message).toContain("2");
    expect(error.message).toContain("3");
  });

  test("params without any placeholder are PARAMS_INVALID", () => {
    expect(errorOf(() => rewritePlaceholders("SELECT 1", 1)).code).toBe("PARAMS_INVALID");
  });

  test("mixing ? and $n is PARAMS_INVALID", () => {
    expect(errorOf(() => rewritePlaceholders("SELECT ?, $2", 2)).code).toBe("PARAMS_INVALID");
    // The count matches here: only the mixing guard refuses it (else "SELECT $1, $1").
    const matching = errorOf(() => rewritePlaceholders("SELECT ?, $1", 1));
    expect(matching.code).toBe("PARAMS_INVALID");
    expect(matching.message).toContain("mixes");
  });

  test("numbered SQL must use exactly n params", () => {
    expect(errorOf(() => rewritePlaceholders("SELECT $1, $3", 2)).code).toBe("PARAMS_INVALID");
    expect(errorOf(() => rewritePlaceholders("SELECT $1", 2)).code).toBe("PARAMS_INVALID");
  });

  test("$n inside strings, comments and dollar quotes does not count", () => {
    expect(rewritePlaceholders("SELECT '$1', $$ $2 $$, ? /* $3 */", 1)).toBe("SELECT '$1', $$ $2 $$, $1 /* $3 */");
  });

  test("the message never contains the SQL", () => {
    const error = errorOf(() => rewritePlaceholders("SELECT secret_value, ?", 2));
    expect(error.message).not.toContain("secret_value");
  });
});

describe("PlaceholderRewriter", () => {
  test("caches the rewritten text and still checks n on every call", () => {
    const rewriter = new PlaceholderRewriter(2);
    expect(rewriter.rewrite("SELECT ?", 1)).toBe("SELECT $1");
    expect(rewriter.rewrite("SELECT ?", 1)).toBe("SELECT $1");
    expect(errorOf(() => rewriter.rewrite("SELECT ?", 2)).code).toBe("PARAMS_INVALID");
  });

  test("evicts beyond its capacity", () => {
    const rewriter = new PlaceholderRewriter(1);
    rewriter.rewrite("SELECT ?", 1);
    rewriter.rewrite("SELECT ?, ?", 2);
    expect(rewriter.size).toBe(1);
  });
});

// ─── Fuzz with a fixed seed ───

/** Mulberry32: small deterministic generator, so a failure always replays. */
function generator(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

type Piece = { readonly sql: string; readonly expected: string; readonly placeholders: number };

/** Fragments whose rewrite is known; `#` in expected marks where the next $n goes. */
const FRAGMENTS: readonly Piece[] = [
  { sql: "?", expected: "#", placeholders: 1 },
  { sql: "??", expected: "?", placeholders: 0 },
  { sql: " 'a?b' ", expected: " 'a?b' ", placeholders: 0 },
  { sql: " 'x''?' ", expected: " 'x''?' ", placeholders: 0 },
  { sql: " E'\\'?' ", expected: " E'\\'?' ", placeholders: 0 },
  { sql: ' "c?" ', expected: ' "c?" ', placeholders: 0 },
  { sql: " $t$ ? '?' $t$ ", expected: " $t$ ? '?' $t$ ", placeholders: 0 },
  { sql: " $$?$$ ", expected: " $$?$$ ", placeholders: 0 },
  { sql: " /* ? /* ? */ ? */ ", expected: " /* ? /* ? */ ? */ ", placeholders: 0 },
  { sql: " -- ?\n", expected: " -- ?\n", placeholders: 0 },
  { sql: " SELECT ", expected: " SELECT ", placeholders: 0 },
  { sql: ", ", expected: ", ", placeholders: 0 },
  { sql: "::int ", expected: "::int ", placeholders: 0 },
  { sql: " a$b ", expected: " a$b ", placeholders: 0 },
];

function randomStatement(next: () => number): { sql: string; expected: string; count: number } {
  const length = 1 + Math.floor(next() * 12);
  let sql = "";
  let expected = "";
  let count = 0;
  for (let index = 0; index < length; index += 1) {
    const piece = FRAGMENTS[Math.floor(next() * FRAGMENTS.length)] as Piece;
    // A space between fragments: "?" next to "??" would read "??" first, by design.
    sql += ` ${piece.sql}`;
    expected += " ";
    for (const char of piece.expected) {
      if (char === "#") {
        count += 1;
        expected += `$${count}`;
      } else expected += char;
    }
  }
  return { sql, expected, count };
}

describe("rewritePlaceholders fuzz (seed 20261121)", () => {
  test("5000 generated statements rewrite as expected", () => {
    const next = generator(20261121);
    for (let run = 0; run < 5000; run += 1) {
      const { sql, expected, count } = randomStatement(next);
      expect(rewritePlaceholders(sql, count)).toBe(expected);
    }
  });

  test("random bytes never throw anything but PARAMS_INVALID", () => {
    const next = generator(7);
    const alphabet = "?$'\"-/*E\\ \nab1;";
    for (let run = 0; run < 5000; run += 1) {
      const length = Math.floor(next() * 40);
      let sql = "";
      for (let index = 0; index < length; index += 1) sql += alphabet[Math.floor(next() * alphabet.length)];
      try {
        rewritePlaceholders(sql, Math.floor(next() * 4));
      } catch (error) {
        expect(error).toBeInstanceOf(DriverError);
        expect((error as DriverError).code).toBe("PARAMS_INVALID");
      }
    }
  });
});

describe("PlaceholderRewriter cache", () => {
  test("a SQL text over 8 KiB is rewritten but not cached", () => {
    const rewriter = new PlaceholderRewriter();
    const long = `SELECT ? ${"-".repeat(9000)}`;
    expect(rewriter.rewrite(long, 1).startsWith("SELECT $1 ")).toBe(true);
    expect(rewriter.size).toBe(0);
    rewriter.rewrite("SELECT ?", 1);
    expect(rewriter.size).toBe(1);
  });
});
