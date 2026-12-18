// driver/src/config/url-format.ts
// URL form: scheme://user:password@host:port/database?key=value&key=value
// The user info ends at the last '@' before the query, so an unencoded '@', '/' or '#'
// in a password still parses; '?', '%' and ':' in a user name must be percent-encoded.
// A '?' in a password must be written %3F too: the query starts at the first '?', so an
// unencoded one cuts the password (and what follows a '@' before it would read as the host).
// A password holding both '@' and '/' is refused as ambiguous: "u:p@db.lan/game@x" could
// otherwise send the password to host "x".

import { DriverError } from "../protocol/envelope";
import {
  addOption,
  type ConnectionParts,
  checkHost,
  checkSocketPath,
  decodePercent,
  invalid,
  type OptionMap,
  parsePort,
  requireUser,
  type Scheme,
} from "./fields";
import { describeKey, isKnownKey } from "./option-keys";

const SCHEME_PATTERN = /^([A-Za-z][A-Za-z0-9+.-]*):\/\//;
const URL_SCHEMES: ReadonlySet<string> = new Set(["mysql", "mariadb", "postgres", "postgresql"]);
const AUTHORITY_ONLY_KEYS: ReadonlySet<string> = new Set(["user", "password"]);
const USER_HINT = "scheme://user:password@host/database";
/** Shown when an '@' follows the first '?': the usual sign of a '?' left unencoded in the password. */
export const QUESTION_MARK_HINT = "if the password holds a '?', write it %3F (the options start at the first '?')";

type Located = { readonly text: string; readonly position: number };

type Authority = { user: string; password: string; host: string | null; port: number | null };

export function looksLikeUrl(text: string): boolean {
  return SCHEME_PATTERN.test(text);
}

// ─── Pieces ───

function readScheme(text: string): { scheme: Scheme; restIndex: number } {
  const match = SCHEME_PATTERN.exec(text);
  const scheme = match?.[1]?.toLowerCase() ?? "";
  if (match === null || !URL_SCHEMES.has(scheme)) {
    throw invalid("unsupported scheme at position 1 (expected mysql://, mariadb://, postgres:// or postgresql://)");
  }
  return { scheme: scheme as Scheme, restIndex: match[0].length };
}

function readUserInfo(info: Located): { user: string; password: string } {
  if (info.text.includes("@") && info.text.includes("/")) {
    throw invalid(
      `user info at position ${info.position} is ambiguous: percent-encode '@' (%40) and '/' (%2F) in the password`,
    );
  }
  const colon = info.text.indexOf(":");
  const userText = colon < 0 ? info.text : info.text.slice(0, colon);
  const passwordText = colon < 0 ? "" : info.text.slice(colon + 1);
  return {
    user: decodePercent(userText, "user", info.position),
    password: decodePercent(passwordText, "password", info.position + colon + 1),
  };
}

function splitHostPort(hostPort: Located): { host: string; portText: string | null; portPosition: number } {
  const { text, position } = hostPort;
  if (text.startsWith("[")) {
    const close = text.indexOf("]");
    const after = close < 0 ? "" : text.slice(close + 1);
    if (close < 0 || (after !== "" && !after.startsWith(":"))) {
      throw invalid(`host at position ${position} is not a valid IPv6 address in brackets`);
    }
    return {
      host: text.slice(0, close + 1),
      portText: after === "" ? null : after.slice(1),
      portPosition: position + close + 2,
    };
  }
  const colon = text.indexOf(":");
  if (colon < 0) return { host: text, portText: null, portPosition: position };
  if (text.indexOf(":", colon + 1) >= 0) {
    throw invalid(`host at position ${position} must put an IPv6 address in brackets`);
  }
  return { host: text.slice(0, colon), portText: text.slice(colon + 1), portPosition: position + colon + 1 };
}

function readHostPort(hostPort: Located): { host: string | null; port: number | null } {
  const { host, portText, portPosition } = splitHostPort(hostPort);
  const port = portText === null ? null : parsePort(portText, portPosition);
  return { host: host === "" ? null : checkHost(host, hostPort.position, false), port };
}

function readAuthority(authority: Located): Authority {
  const at = authority.text.lastIndexOf("@");
  const credentials =
    at < 0
      ? { user: "", password: "" }
      : readUserInfo({ text: authority.text.slice(0, at), position: authority.position });
  const hostPort = readHostPort({ text: authority.text.slice(at + 1), position: authority.position + at + 1 });
  return { ...credentials, ...hostPort };
}

function readDatabase(path: Located): string | null {
  if (path.text.includes("/")) throw invalid(`database at position ${path.position} must not contain '/'`);
  return path.text === "" ? null : decodePercent(path.text, "database", path.position);
}

// ─── Query ───

function readQueryPair(pair: Located): { key: string; value: string } {
  const equals = pair.text.indexOf("=");
  if (equals < 0) throw invalid(`option ${describeKey(pair.text)} at position ${pair.position} has no '='`);
  return {
    key: decodePercent(pair.text.slice(0, equals), "option key", pair.position),
    value: decodePercent(pair.text.slice(equals + 1), "option value", pair.position),
  };
}

function readQuery(query: Located): { options: OptionMap; socketPath: string | null } {
  const options: OptionMap = new Map();
  let socketPath: string | null = null;
  let offset = 0;
  for (const piece of query.text.split("&")) {
    const position = query.position + offset;
    offset += piece.length + 1;
    if (piece === "") continue;
    const { key, value } = readQueryPair({ text: piece, position });
    const lowerKey = key.toLowerCase();
    if (AUTHORITY_ONLY_KEYS.has(lowerKey)) {
      throw invalid(`key "${lowerKey}" at position ${position} belongs in the URL authority (${USER_HINT})`);
    }
    if (lowerKey === "host" && !value.startsWith("/")) {
      throw invalid(
        `key "host" at position ${position} must be an absolute socket path; put the host name before the path`,
      );
    }
    if (lowerKey === "host" || lowerKey === "socketpath") {
      if (socketPath !== null) throw invalid(`duplicate key "socketPath" at position ${position}`);
      socketPath = checkSocketPath(value, "socketPath", position);
      continue;
    }
    addOption(options, { key, value, position });
  }
  return { options, socketPath };
}

// ─── Entry ───

/** An unknown option holding an '@' is most likely the end of a password cut at a '?'. */
function cutPasswordSuspected(options: OptionMap): boolean {
  for (const [lowerKey, option] of options) {
    if (!isKnownKey(lowerKey) && `${option.key}=${option.value}`.includes("@")) return true;
  }
  return false;
}

/**
 * `base` is the 0-based offset of `text` in the original convar value. A refusal of a URL whose
 * options hold an '@' gets the %3F hint: the password was probably cut at a '?'.
 */
export function parseUrl(text: string, base: number): ConnectionParts {
  try {
    return parseUrlParts(text, base);
  } catch (error) {
    const queryIndex = text.indexOf("?");
    if (!(error instanceof DriverError) || error.code !== "CONFIG_INVALID") throw error;
    if (queryIndex < 0 || !text.includes("@", queryIndex)) throw error;
    throw new DriverError(error.code, `${error.message}; ${QUESTION_MARK_HINT}`, error.details);
  }
}

function parseUrlParts(text: string, base: number): ConnectionParts {
  const { scheme, restIndex } = readScheme(text);
  const rest = text.slice(restIndex);
  const queryIndex = rest.indexOf("?");
  const beforeQuery = queryIndex < 0 ? rest : rest.slice(0, queryIndex);
  const at = beforeQuery.lastIndexOf("@");
  const slash = beforeQuery.indexOf("/", at + 1);
  const authorityEnd = slash < 0 ? beforeQuery.length : slash;
  const position = (index: number): number => base + restIndex + index + 1;

  const authority = readAuthority({ text: beforeQuery.slice(0, authorityEnd), position: position(0) });
  const database =
    slash < 0 ? null : readDatabase({ text: beforeQuery.slice(slash + 1), position: position(slash + 1) });
  const query =
    queryIndex < 0
      ? { options: new Map(), socketPath: null }
      : readQuery({ text: rest.slice(queryIndex + 1), position: position(queryIndex + 1) });

  return {
    scheme,
    host: authority.host,
    port: authority.port,
    socketPath: query.socketPath,
    user: requireUser(authority.user, USER_HINT),
    password: authority.password,
    database,
    options: query.options,
    passwordCutSuspected: cutPasswordSuspected(query.options),
  };
}
