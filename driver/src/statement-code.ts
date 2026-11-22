// driver/src/statement-code.ts
// The code of a statement without its string literals and comments, for the session guard
// (statement-guard.ts, A-15 and its G2 review). A call the server runs must stay visible:
// string literals ('…', E'…', "…" when MySQL reads it as a string, $tag$…$tag$) are blanked,
// comments are blanked (nested in PostgreSQL), MySQL and MariaDB executable comments
// (/*! … */, /*M! … */) are unwrapped because the server runs their content, quoted
// identifiers ("…", `…`) keep their name, and PostgreSQL U&"…" identifiers are decoded.
// The guard does not know the dialect or the server's SQL mode, so it reads the statement
// every plausible way and acts on any reading: a false positive only drops the connection.

import { blockCommentEnd } from "./protocol/placeholders";

/** /*! or /*M! with an optional version: MySQL and MariaDB run the content. */
export const EXECUTABLE_COMMENT = /^\/\*M?!\d*/;

/** How a backslash inside a '…' literal is read. */
type Backslash = "escape" | "literal" | "prefixed";

type Lexing = {
  readonly mysql: boolean;
  readonly backslash: Backslash;
  /** MySQL without ANSI_QUOTES reads "…" as a string literal. */
  readonly doubleQuoteString: boolean;
};

/** MySQL with and without NO_BACKSLASH_ESCAPES and ANSI_QUOTES; PostgreSQL with and without standard strings. */
const LEXINGS: readonly Lexing[] = [
  { mysql: true, backslash: "escape", doubleQuoteString: true },
  { mysql: true, backslash: "literal", doubleQuoteString: true },
  { mysql: true, backslash: "escape", doubleQuoteString: false },
  { mysql: true, backslash: "literal", doubleQuoteString: false },
  { mysql: false, backslash: "prefixed", doubleQuoteString: false },
  { mysql: false, backslash: "escape", doubleQuoteString: false },
];

const WORD_CHAR = /[A-Za-z0-9_$]/;
const DOLLAR_TAG = /^\$(?:[A-Za-z_][A-Za-z0-9_]*)?\$/;
const UESCAPE = /^\s*uescape\s*'([^'])'/i;
// biome-ignore lint/suspicious/noControlCharactersInRegex: MySQL ends "-- " on a space or a control character.
const MYSQL_DASH_COMMENT = /^--(?:[\s\x00-\x1f]|$)/;
const HEX4 = /^[0-9A-Fa-f]{4}/;
const HEX6 = /^[0-9A-Fa-f]{6}/;
const BLANK = " ";

type Token = { readonly text: string; readonly end: number };

function isWordChar(char: string | undefined): boolean {
  return char !== undefined && WORD_CHAR.test(char);
}

/** The character before `index` is not part of a word (so a prefix like E or U& stands alone). */
function startsWord(sql: string, index: number): boolean {
  return !isWordChar(sql[index - 1]);
}

function lineEnd(sql: string, from: number, terminators: RegExp): number {
  for (let index = from; index < sql.length; index += 1) {
    if (terminators.test(sql[index] as string)) return index + 1;
  }
  return sql.length;
}

/** Index after a literal opened by `quote` at `start` ('' and, when escaping, \x inside). */
function literalEnd(sql: string, start: number, quote: string, escapes: boolean): number {
  let index = start + 1;
  while (index < sql.length) {
    const char = sql[index];
    if (escapes && char === "\\") index += 2;
    else if (char !== quote) index += 1;
    else if (sql[index + 1] === quote) index += 2;
    else return index + 1;
  }
  return sql.length;
}

/** Content and end of an identifier quoted by `quote` (a doubled quote stands for itself). */
function quotedIdentifier(sql: string, start: number, quote: string): Token {
  let text = "";
  let index = start + 1;
  while (index < sql.length) {
    const char = sql[index] as string;
    if (char !== quote) {
      text += char;
      index += 1;
    } else if (sql[index + 1] === quote) {
      text += quote;
      index += 2;
    } else return { text, end: index + 1 };
  }
  return { text, end: sql.length };
}

/** Decodes the escapes of a U&"…" identifier: \XXXX, \+XXXXXX and a doubled escape character. */
export function decodeUnicodeEscapes(text: string, escapeChar: string): string {
  let decoded = "";
  let index = 0;
  while (index < text.length) {
    const char = text[index] as string;
    const rest = text.slice(index + 1);
    if (char !== escapeChar) {
      decoded += char;
      index += 1;
    } else if (rest.startsWith(escapeChar)) {
      decoded += escapeChar;
      index += 2;
    } else if (rest.startsWith("+") && HEX6.test(rest.slice(1))) {
      decoded += String.fromCodePoint(Number.parseInt(rest.slice(1, 7), 16));
      index += 8;
    } else if (HEX4.test(rest)) {
      decoded += String.fromCodePoint(Number.parseInt(rest.slice(0, 4), 16));
      index += 5;
    } else {
      decoded += char;
      index += 1;
    }
  }
  return decoded;
}

/** A PostgreSQL identifier "…", decoded when it is U&"…" (with an optional UESCAPE clause). */
function postgresIdentifier(sql: string, start: number): Token {
  const identifier = quotedIdentifier(sql, start, '"');
  const unicode = sql.slice(start - 2, start).toLowerCase() === "u&" && startsWord(sql, start - 2);
  if (!unicode) return identifier;
  const clause = UESCAPE.exec(sql.slice(identifier.end));
  const escapeChar = clause === null ? "\\" : (clause[1] as string);
  const end = clause === null ? identifier.end : identifier.end + clause[0].length;
  return { text: decodeUnicodeEscapes(identifier.text, escapeChar), end };
}

/** A comment at `index` and its end, with the opener length of an executable comment; null when none. */
function comment(sql: string, index: number, lexing: Lexing): { end: number; executable: boolean } | null {
  if (lexing.mysql) {
    if (sql[index] === "#" || MYSQL_DASH_COMMENT.test(sql.slice(index, index + 3))) {
      return { end: lineEnd(sql, index, /\n/), executable: false };
    }
    if (!sql.startsWith("/*", index)) return null;
    const opener = EXECUTABLE_COMMENT.exec(sql.slice(index, index + 16));
    if (opener !== null) return { end: index + opener[0].length, executable: true };
    const close = sql.indexOf("*/", index + 2);
    return { end: close === -1 ? sql.length : close + 2, executable: false };
  }
  if (sql.startsWith("--", index)) return { end: lineEnd(sql, index, /[\r\n]/), executable: false };
  if (sql.startsWith("/*", index)) return { end: blockCommentEnd(sql, index), executable: false };
  return null;
}

/** A literal at `index` (blanked) or a quoted identifier (its name); null when none starts there. */
function quoted(sql: string, index: number, lexing: Lexing): Token | null {
  const char = sql[index];
  if (char === "'") {
    const prefixed = /[Ee]/.test(sql[index - 1] ?? "") && startsWord(sql, index - 1);
    const escapes = lexing.backslash === "escape" || (lexing.backslash === "prefixed" && prefixed);
    return { text: BLANK, end: literalEnd(sql, index, "'", escapes) };
  }
  if (char === '"') {
    if (lexing.doubleQuoteString) {
      return { text: BLANK, end: literalEnd(sql, index, '"', lexing.backslash === "escape") };
    }
    return lexing.mysql ? quotedIdentifier(sql, index, '"') : postgresIdentifier(sql, index);
  }
  if (char === "`" && lexing.mysql) return quotedIdentifier(sql, index, "`");
  if (char === "$" && !lexing.mysql && startsWord(sql, index)) {
    const tag = DOLLAR_TAG.exec(sql.slice(index));
    if (tag === null) return null;
    const close = sql.indexOf(tag[0], index + tag[0].length);
    return { text: BLANK, end: close === -1 ? sql.length : close + tag[0].length };
  }
  return null;
}

function codeText(sql: string, lexing: Lexing): string {
  let code = "";
  let index = 0;
  let openExecutable = 0;
  while (index < sql.length) {
    if (openExecutable > 0 && sql.startsWith("*/", index)) {
      openExecutable -= 1;
      code += BLANK;
      index += 2;
      continue;
    }
    const found = comment(sql, index, lexing);
    if (found !== null) {
      if (found.executable) openExecutable += 1;
      code += BLANK;
      index = found.end;
      continue;
    }
    const token = quoted(sql, index, lexing);
    if (token !== null) {
      code += token.text;
      index = token.end;
      continue;
    }
    code += sql[index];
    index += 1;
  }
  return code;
}

/** The statement's code under each lexing, without duplicates. */
export function codeReadings(sql: string): string[] {
  return [...new Set(LEXINGS.map((lexing) => codeText(sql, lexing)))];
}
