// driver/src/protocol/placeholders.ts
// "?" → "$1…$n" for PostgreSQL, in the driver only (ADR 0009). The lexer skips what the
// server never reads as a placeholder: '…' (standard_conforming_strings=on, forced at
// connection), E'…' with backslash escapes, "…", $tag$…$tag$, -- comments and nested
// /* */ comments. "??" is a literal "?" (jsonb operators), in SQL numbered with $n too.
// SQL already numbered with $n and without "?" is otherwise left as it is. Mixing both, or
// a count other than n, is PARAMS_INVALID.

import { DriverError } from "./envelope";
import { LruCache } from "./lru";

type Scan = {
  /** The SQL with every "?" placeholder numbered and every "??" made a single "?". */
  readonly text: string;
  readonly questionMarks: number;
  /** Highest $n found outside literals and comments (0 when none). */
  readonly highestNumbered: number;
};

const DEFAULT_CAPACITY = 256;
/** Longer SQL texts (generated ones, as a rule) are scanned on every call, never cached. */
const MAX_CACHED_SQL_CHARS = 8192;
const LINE_END = /[\r\n]/g;
const IDENTIFIER_CHAR = /[A-Za-z0-9_$\u0080-\uffff]/;
const TAG_START = /[A-Za-z_\u0080-\uffff]/;
const TAG_CHAR = /[A-Za-z0-9_\u0080-\uffff]/;
const DIGIT = /[0-9]/;

function invalid(message: string): DriverError {
  return new DriverError("PARAMS_INVALID", message);
}

function isIdentifierChar(char: string | undefined): boolean {
  return char !== undefined && IDENTIFIER_CHAR.test(char);
}

/** End (exclusive) of a quoted run opened at `start`; a doubled quote stays inside. */
function quotedEnd(sql: string, start: number, quote: string, backslashEscapes: boolean): number {
  let index = start + 1;
  while (index < sql.length) {
    const char = sql[index];
    if (backslashEscapes && char === "\\") index += 2;
    else if (char !== quote) index += 1;
    else if (sql[index + 1] === quote) index += 2;
    else return index + 1;
  }
  return sql.length;
}

/** "$tag$" at `start` (the tag may be empty), or null when this "$" opens no dollar quote. */
function dollarTag(sql: string, start: number): string | null {
  let index = start + 1;
  if (sql[index] === "$") return "$$";
  if (!TAG_START.test(sql[index] ?? "")) return null;
  while (index < sql.length && TAG_CHAR.test(sql[index] as string)) index += 1;
  return sql[index] === "$" ? sql.slice(start, index + 1) : null;
}

/** End (exclusive) of a block comment at `start`, nested ones included (PostgreSQL). */
export function blockCommentEnd(sql: string, start: number): number {
  let depth = 0;
  let index = start;
  while (index < sql.length) {
    if (sql.startsWith("/*", index)) {
      depth += 1;
      index += 2;
    } else if (sql.startsWith("*/", index)) {
      depth -= 1;
      index += 2;
      if (depth === 0) return index;
    } else index += 1;
  }
  return sql.length;
}

/** A -- comment ends at \r or \n, as in the PostgreSQL scanner. */
function lineCommentEnd(sql: string, start: number): number {
  LINE_END.lastIndex = start;
  const found = LINE_END.exec(sql);
  return found === null ? sql.length : found.index + 1;
}

/** E'…' or e'…' not glued to a longer identifier (name'x' is not an escape string). */
function isEscapeString(sql: string, index: number): boolean {
  const char = sql[index];
  return (char === "E" || char === "e") && sql[index + 1] === "'" && !isIdentifierChar(sql[index - 1]);
}

/** End (exclusive) of a literal, identifier or comment starting at `index`, or -1. */
function skippedEnd(sql: string, index: number): number {
  const char = sql[index];
  if (isEscapeString(sql, index)) return quotedEnd(sql, index + 1, "'", true);
  if (char === "'" || char === '"') return quotedEnd(sql, index, char, false);
  if (sql.startsWith("--", index)) return lineCommentEnd(sql, index);
  if (sql.startsWith("/*", index)) return blockCommentEnd(sql, index);
  if (char !== "$" || isIdentifierChar(sql[index - 1])) return -1;
  const tag = dollarTag(sql, index);
  if (tag === null) return -1;
  const close = sql.indexOf(tag, index + tag.length);
  return close === -1 ? sql.length : close + tag.length;
}

/** Number of a "$n" placeholder at `index` and the index after it, or null. */
function numbered(sql: string, index: number): { value: number; end: number } | null {
  if (sql[index] !== "$" || isIdentifierChar(sql[index - 1]) || !DIGIT.test(sql[index + 1] ?? "")) return null;
  let end = index + 1;
  while (end < sql.length && DIGIT.test(sql[end] as string)) end += 1;
  return { value: Number(sql.slice(index + 1, end)), end };
}

function scan(sql: string): Scan {
  const parts: string[] = [];
  let questionMarks = 0;
  let highestNumbered = 0;
  let copied = 0;
  let index = 0;
  while (index < sql.length) {
    const skipped = skippedEnd(sql, index);
    if (skipped !== -1) {
      index = skipped;
      continue;
    }
    const dollar = numbered(sql, index);
    if (dollar !== null) {
      highestNumbered = Math.max(highestNumbered, dollar.value);
      index = dollar.end;
      continue;
    }
    if (sql[index] !== "?") {
      index += 1;
      continue;
    }
    parts.push(sql.slice(copied, index));
    if (sql[index + 1] === "?") {
      parts.push("?");
      index += 2;
    } else {
      questionMarks += 1;
      parts.push(`$${questionMarks}`);
      index += 1;
    }
    copied = index;
  }
  parts.push(sql.slice(copied));
  return { text: parts.join(""), questionMarks, highestNumbered };
}

/** The rewritten SQL for n params; the messages give counts, never SQL. */
function checked(result: Scan, count: number): string {
  if (result.questionMarks > 0 && result.highestNumbered > 0) {
    throw invalid("the SQL mixes ? and $n placeholders; use ? only");
  }
  const found = result.questionMarks > 0 ? result.questionMarks : result.highestNumbered;
  if (found !== count) throw invalid(`the SQL has ${found} placeholders but n is ${count}`);
  return result.text;
}

export function rewritePlaceholders(sql: string, count: number): string {
  return checked(scan(sql), count);
}

/** One rewriter per driver: the scan of a SQL text is cached, n is checked on every call. */
export class PlaceholderRewriter {
  private readonly cache: LruCache<string, Scan>;

  constructor(capacity = DEFAULT_CAPACITY) {
    this.cache = new LruCache(capacity, () => undefined);
  }

  get size(): number {
    return this.cache.size;
  }

  rewrite(sql: string, count: number): string {
    let result = this.cache.get(sql);
    if (result === undefined) {
      result = scan(sql);
      if (sql.length <= MAX_CACHED_SQL_CHARS) this.cache.set(sql, result);
    }
    return checked(result, count);
  }
}
