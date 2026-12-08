// driver/src/config/keyvalue-format.ts
// oxmysql key=value form: "host=localhost;user=root;password=...;database=es", with its
// aliases. Always the MySQL dialect. Values are taken as written (no percent-decoding),
// so a password cannot contain ';'. Keys and values are trimmed, except the password,
// which keeps its spaces as oxmysql does: only when it is the last key without a final ';'
// does it lose its trailing spaces, since the whole string is trimmed first.

import {
  addOption,
  type ConnectionParts,
  checkHost,
  checkSocketPath,
  invalid,
  type OptionMap,
  parsePort,
  requireUser,
} from "./fields";
import { CONNECTION_FIELD_ALIASES, type ConnectionField, describeKey } from "./option-keys";

type Field = ConnectionField;

const USER_HINT = "user=...";

type Entry = {
  readonly key: string;
  /** Trimmed value; `rawValue` keeps the spaces, for the password only. */
  readonly value: string;
  readonly rawValue: string;
  readonly position: number;
};

function readEntry(segment: string, position: number): Entry | null {
  if (segment.trim() === "") return null;
  const equals = segment.indexOf("=");
  if (equals < 0) throw invalid(`segment at position ${position} has no '='`);
  const rawKey = segment.slice(0, equals);
  const key = rawKey.trim();
  if (key === "") throw invalid(`empty key at position ${position}`);
  const keyPosition = position + rawKey.indexOf(key);
  const rawValue = segment.slice(equals + 1);
  return { key, value: rawValue.trim(), rawValue, position: keyPosition };
}

function readEntries(text: string, base: number): Entry[] {
  const entries: Entry[] = [];
  let offset = 0;
  for (const segment of text.split(";")) {
    const entry = readEntry(segment, base + offset + 1);
    offset += segment.length + 1;
    if (entry !== null) entries.push(entry);
  }
  return entries;
}

function aliasOf(key: string): Field | undefined {
  return CONNECTION_FIELD_ALIASES.get(key.toLowerCase().replace(/\s+/g, " "));
}

function toParts(fields: ReadonlyMap<Field, Entry>, options: OptionMap): ConnectionParts {
  const host = fields.get("host");
  const port = fields.get("port");
  const socket = fields.get("socketPath");
  const hostIsSocket = host?.value.startsWith("/") === true;
  const socketEntry = socket ?? (hostIsSocket ? host : undefined);
  return {
    scheme: "keyvalue",
    host: host === undefined || hostIsSocket || host.value === "" ? null : checkHost(host.value, host.position, true),
    port: port === undefined ? null : parsePort(port.value, port.position),
    socketPath:
      socketEntry === undefined ? null : checkSocketPath(socketEntry.value, "socketPath", socketEntry.position),
    user: requireUser(fields.get("user")?.value ?? "", USER_HINT),
    password: fields.get("password")?.rawValue ?? "",
    database: fields.get("database")?.value || null,
    options,
    socketHostIgnored: hostIsSocket && socket !== undefined,
  };
}

/** `base` is the 0-based offset of `text` in the original convar value. */
export function parseKeyValue(text: string, base: number): ConnectionParts {
  const fields = new Map<Field, Entry>();
  const options: OptionMap = new Map();
  for (const entry of readEntries(text, base)) {
    const field = aliasOf(entry.key);
    if (field === undefined) {
      addOption(options, { key: entry.key, value: entry.value, position: entry.position });
      continue;
    }
    if (fields.has(field)) throw invalid(`duplicate ${describeKey(entry.key)} at position ${entry.position}`);
    fields.set(field, entry);
  }
  return toParts(fields, options);
}
