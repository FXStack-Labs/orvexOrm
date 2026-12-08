// driver/tests/unit/fuzz/parsers.test.ts
// Parser fuzz (plan 2.0, J12): every parser of server bytes and of the connection string,
// fed valid inputs mutated at random and random bytes, either returns or throws a
// DriverError. A RangeError, TypeError or any other exception would escape the typed error
// path. ORVEX_FUZZ_RUNS sets the inputs per parser: 50 000 in CI, 1 000 000 for the nightly
// run. Fixed seeds in CI; the nightly run sets ORVEX_FUZZ_SEED to a new base every night and
// prints it, and a failure names the command that replays it up to the failing input:
// ORVEX_FUZZ_SEED=<base> ORVEX_FUZZ_RUNS=<run + 1> (seed.ts, A-27).

import { describe, expect, test } from "bun:test";
import { parseConnectionString } from "../../../src/config/connection-string";
import { decodeBinaryRow } from "../../../src/mysql/binary-row";
import { type Column, parseColumn } from "../../../src/mysql/column";
import { COLUMN_TYPE as T } from "../../../src/mysql/constants";
import { parseErrPacket } from "../../../src/mysql/err-packet";
import { MysqlFramer } from "../../../src/mysql/framing";
import { parseGreeting } from "../../../src/mysql/handshake";
import { parseEofPacket, parseOkPacket } from "../../../src/mysql/ok-packet";
import { decodeTextRow } from "../../../src/mysql/text-row";
import type { DecodeSettings } from "../../../src/mysql/values";
import { OID } from "../../../src/postgres/constants";
import { decodeValue } from "../../../src/postgres/decode";
import { parseNotice } from "../../../src/postgres/errors";
import { readFields, readRow } from "../../../src/postgres/extended-query";
import { PgFramer } from "../../../src/postgres/framing";
import { DriverError } from "../../../src/protocol/envelope";
import { pg } from "../../support/fake-pg-server";
import { errPacket, greeting } from "../../support/mysql-packets";
import { binaryRow, columnDef, eof, ok, textRow } from "../../support/mysql-results";
import { fuzzBaseSeed, fuzzRuns, parserSeed } from "./seed";

const RUNS = fuzzRuns(process.env.ORVEX_FUZZ_RUNS);
const BASE_SEED = fuzzBaseSeed(process.env.ORVEX_FUZZ_SEED);
const FUZZ_TIMEOUT_MS = Math.max(60_000, RUNS / 10);
const SETTINGS: readonly DecodeSettings[] = [{ timezone: "local" }, { timezone: "utc" }, { timezone: "+02:00" }];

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

type Random = () => number;

function int(next: Random, below: number): number {
  return Math.floor(next() * below);
}

function randomBytes(next: Random, max: number): Buffer {
  return Buffer.from(Array.from({ length: int(next, max + 1) }, () => int(next, 256)));
}

/** Bytes that matter to parsers: length markers, NUL, high bits. */
const INTERESTING = [0x00, 0x01, 0x7f, 0x80, 0xfb, 0xfc, 0xfd, 0xfe, 0xff];

/** One mutation of `seed`: flipped bits, a cut, inserted, removed or overwritten bytes. */
function mutate(next: Random, seed: Buffer): Buffer {
  const bytes = Buffer.from(seed);
  switch (int(next, 6)) {
    case 0:
      return bytes.subarray(0, int(next, bytes.length + 1));
    case 1: {
      for (let flips = 1 + int(next, 4); flips > 0 && bytes.length > 0; flips -= 1) {
        const at = int(next, bytes.length);
        bytes[at] = (bytes[at] as number) ^ (1 << int(next, 8));
      }
      return bytes;
    }
    case 2: {
      const at = int(next, bytes.length + 1);
      return Buffer.concat([bytes.subarray(0, at), randomBytes(next, 8), bytes.subarray(at)]);
    }
    case 3: {
      const at = int(next, bytes.length + 1);
      return Buffer.concat([bytes.subarray(0, at), bytes.subarray(at + 1 + int(next, 8))]);
    }
    case 4: {
      if (bytes.length > 0) bytes[int(next, bytes.length)] = INTERESTING[int(next, INTERESTING.length)] as number;
      return bytes;
    }
    default:
      return randomBytes(next, 64);
  }
}

/** Inputs alternate between mutated seeds and pure random bytes. */
function inputs(
  seedValue: number,
  seeds: readonly Buffer[],
): Iterable<{ readonly run: number; readonly bytes: Buffer }> {
  const next = generator(seedValue);
  return {
    *[Symbol.iterator]() {
      for (let run = 0; run < RUNS; run += 1) {
        const seed = seeds[int(next, seeds.length)] as Buffer;
        yield { run, bytes: int(next, 4) === 0 ? randomBytes(next, 96) : mutate(next, seed) };
      }
    },
  };
}

/**
 * Returns the first input whose failure is not a DriverError, or null. `parser` numbers the
 * parser (its fixed seed in CI); the leak names ORVEX_FUZZ_SEED and ORVEX_FUZZ_RUNS, which
 * replay it: the inputs depend on the seed only, the runs just have to reach the failing one.
 */
function firstEscape(parser: number, seeds: readonly Buffer[], parse: (bytes: Buffer, run: number) => unknown) {
  for (const { run, bytes } of inputs(parserSeed(BASE_SEED, parser), seeds)) {
    try {
      parse(bytes, run);
    } catch (error) {
      if (!(error instanceof DriverError)) {
        const replay = `ORVEX_FUZZ_SEED=${BASE_SEED} ORVEX_FUZZ_RUNS=${run + 1}`;
        return { replay, run, hex: bytes.toString("hex"), error: String(error) };
      }
    }
  }
  return null;
}

/** One column of each decoded type. */
const COLUMNS: readonly Column[] = [
  { name: "id", type: T.LONG },
  { name: "big", type: T.LONGLONG, flags: 32 },
  { name: "tiny", type: T.TINY, length: 1 },
  { name: "price", type: T.NEWDECIMAL },
  { name: "ratio", type: T.FLOAT },
  { name: "score", type: T.DOUBLE },
  { name: "born", type: T.DATE },
  { name: "seen", type: T.DATETIME },
  { name: "at", type: T.TIMESTAMP },
  { name: "span", type: T.TIME },
  { name: "year", type: T.YEAR },
  { name: "bits", type: T.BIT },
  { name: "meta", type: T.JSON },
  { name: "name", type: T.VAR_STRING },
  { name: "blob", type: T.BLOB, charset: 63 },
].map((spec) => parseColumn(columnDef(spec)));

const DATETIME_BYTES = Buffer.from([7, 0xe8, 0x07, 11, 22, 10, 30, 0]);

describe(`parser fuzz, ${RUNS} inputs per parser`, () => {
  test(
    "MySQL framing",
    () => {
      const seeds = [Buffer.from([1, 0, 0, 0, 0x0e]), Buffer.from([3, 0, 0, 0, 1, 2, 3, 0xff, 0xff, 0xff, 1])];
      const leak = firstEscape(1, seeds, (bytes) => {
        const framer = new MysqlFramer(1024);
        framer.push(bytes);
        framer.push(bytes);
      });
      expect(leak).toBeNull();
    },
    FUZZ_TIMEOUT_MS,
  );

  test(
    "MySQL greeting, OK, EOF and ERR packets, column definitions",
    () => {
      const seeds = [
        greeting(),
        greeting({ version: "5.5.5-10.4.34-MariaDB" }),
        ok({}),
        eof({}),
        errPacket(1062, "23000", "Duplicate entry 'x' for key 'k'"),
        columnDef({ name: "id", type: T.LONG }),
      ];
      const parsers = [
        (bytes: Buffer) => parseGreeting(bytes),
        (bytes: Buffer) => parseGreeting(bytes, { encrypted: true }),
        parseOkPacket,
        parseEofPacket,
        parseErrPacket,
        parseColumn,
      ];
      const leak = firstEscape(2, seeds, (bytes, run) =>
        (parsers[run % parsers.length] as (b: Buffer) => unknown)(bytes),
      );
      expect(leak).toBeNull();
    },
    FUZZ_TIMEOUT_MS,
  );

  test(
    "MySQL text and binary rows",
    () => {
      const text = textRow([
        "1",
        "18446744073709551615",
        "1",
        "12.50",
        "1.5",
        "2.25",
        "2024-11-22",
        "2024-11-22 10:30:00",
        "2024-11-22 10:30:00",
        "-838:59:59",
        "2024",
        Buffer.from([5]),
        "{}",
        "ann",
        Buffer.from([0, 1]),
      ]);
      const binary = binaryRow([
        Buffer.from([1, 0, 0, 0]),
        Buffer.alloc(8, 0xff),
        Buffer.from([1]),
        Buffer.from("\x0512.50"),
        Buffer.from([0, 0, 0xc0, 0x3f]),
        Buffer.alloc(8),
        Buffer.from([4, 0xe8, 0x07, 11, 22]),
        DATETIME_BYTES,
        DATETIME_BYTES,
        Buffer.from([8, 1, 34, 0, 0, 0, 22, 59, 59]),
        Buffer.from([0xe8, 0x07]),
        Buffer.from([1, 5]),
        Buffer.from("\x02{}"),
        Buffer.from("\x03ann"),
        Buffer.from([2, 0, 1]),
      ]);
      // Valid seeds: the mutations then reach every decoder.
      expect(decodeTextRow(text, COLUMNS, { timezone: "utc" })).toHaveLength(COLUMNS.length);
      expect(decodeBinaryRow(binary, COLUMNS, { timezone: "utc" })).toHaveLength(COLUMNS.length);
      const leak = firstEscape(3, [text, binary], (bytes, run) => {
        const settings = SETTINGS[run % SETTINGS.length] as DecodeSettings;
        return run % 2 === 0 ? decodeTextRow(bytes, COLUMNS, settings) : decodeBinaryRow(bytes, COLUMNS, settings);
      });
      expect(leak).toBeNull();
    },
    FUZZ_TIMEOUT_MS,
  );

  test(
    "PostgreSQL framing, notices, row descriptions and rows",
    () => {
      const oids = [
        OID.BOOL,
        OID.BYTEA,
        OID.INT8,
        OID.INT2,
        OID.INT4,
        OID.TEXT,
        OID.JSON,
        OID.FLOAT4,
        OID.FLOAT8,
        OID.DATE,
        OID.TIME,
        OID.TIMESTAMP,
        OID.TIMESTAMPTZ,
        OID.INTERVAL,
        OID.NUMERIC,
        OID.UUID,
        OID.JSONB,
      ];
      const fields = oids.map((typeOid, index) => ({ name: `c${index}`, typeOid }));
      const values = [
        "t",
        "\\x0001",
        "9223372036854775807",
        "-32768",
        "42",
        "text",
        "{}",
        "1.5",
        "-2.25e10",
        "2024-11-22",
        "10:30:00",
        "2024-11-22 10:30:00.123456",
        "2024-11-22 10:30:00+02",
        "1 day",
        "12.50",
        "00000000-0000-0000-0000-000000000000",
        "[]",
      ];
      const description = pg.rowDescription(oids.map((oid, index) => [`c${index}`, oid] as const)).subarray(5);
      const row = pg.dataRow(values).subarray(5);
      const notice = pg.error("23505", "duplicate key", "ERROR", { n: "users_key", D: "Key (id)=(1)" }).subarray(5);
      const framed = Buffer.concat([pg.ready(), pg.complete("INSERT 0 1")]);
      expect(readRow(row, readFields(description), { timezone: "utc" })).toHaveLength(oids.length);
      // Bytes after the last column are refused, as the MySQL row decoders do (A-28).
      expect(() => readRow(Buffer.concat([row, Buffer.from([0])]), fields, { timezone: "utc" })).toThrow(
        expect.objectContaining({ code: "PROTOCOL_ERROR" }),
      );
      const leak = firstEscape(4, [description, row, notice, framed], (bytes, run) => {
        const settings = SETTINGS[run % SETTINGS.length] as DecodeSettings;
        switch (run % 5) {
          case 0:
            return readFields(bytes);
          case 1:
            return readRow(bytes, fields, settings);
          case 2:
            return parseNotice(bytes);
          case 3:
            return decodeValue(oids[run % oids.length] as number, bytes, settings);
          default:
            return new PgFramer(1024).push(bytes);
        }
      });
      expect(leak).toBeNull();
    },
    FUZZ_TIMEOUT_MS,
  );

  test(
    "connection strings",
    () => {
      const seeds = [
        "mysql://user:p%40ss@127.0.0.1:3306/game?sslmode=verify-full&connectTimeout=5000",
        "postgres://u:p@[::1]:5432/db?sslmode=require&sslrootcert=certs/ca.pem",
        "mariadb://root@localhost/db?socketPath=/run/mysqld/mysqld.sock",
        "host=127.0.0.1;user=root;password='a;b';database=game;port=3306",
      ].map((text) => Buffer.from(text, "utf8"));
      const leak = firstEscape(5, seeds, (bytes) => parseConnectionString(bytes.toString("latin1")));
      expect(leak).toBeNull();
    },
    FUZZ_TIMEOUT_MS,
  );
});
