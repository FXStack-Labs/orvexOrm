// driver/tests/unit/config/options.test.ts

import { describe, expect, test } from "bun:test";
import type { RawOption } from "../../../src/config/connection-string";
import { DEFAULT_OPTIONS, resolveOptions } from "../../../src/config/options";
import { DriverError } from "../../../src/protocol/envelope";

const SENTINEL = "S3ntinel-Pa55";

function raw(entries: Record<string, string>): ReadonlyMap<string, RawOption> {
  let position = 1;
  const map = new Map<string, RawOption>();
  for (const [key, value] of Object.entries(entries)) {
    map.set(key.toLowerCase(), { key, value, position });
    position += key.length + value.length + 2;
  }
  return map;
}

function errorOf(entries: Record<string, string>): DriverError {
  try {
    resolveOptions(raw(entries));
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected resolveOptions to throw");
}

describe("resolveOptions: defaults", () => {
  test("uses the safe defaults of plan §8", () => {
    const { options, warnings } = resolveOptions(new Map());

    expect(options).toEqual(DEFAULT_OPTIONS);
    expect(options).toMatchObject({
      poolSize: 10,
      maxRows: 10_000,
      timezone: "local",
      allowCleartextPassword: false,
      sslmode: undefined,
      rootCert: null,
    });
    expect(options.connectTimeoutMs).toBeGreaterThan(0);
    expect(options.acquireTimeoutMs).toBeGreaterThan(0);
    expect(options.maxWaiting).toBeGreaterThan(0);
    expect(options.maxResultBytes).toBeGreaterThan(0);
    expect(warnings).toEqual([]);
  });
});

describe("resolveOptions: numbers", () => {
  test.each([
    [{ poolSize: "25" }, "poolSize", 25],
    [{ connectionLimit: "5" }, "poolSize", 5],
    [{ connectTimeout: "5000" }, "connectTimeoutMs", 5000],
    [{ connect_timeout: "5" }, "connectTimeoutMs", 5000],
    [{ acquireTimeout: "2500" }, "acquireTimeoutMs", 2500],
    [{ maxWaiting: "50" }, "maxWaiting", 50],
    [{ maxRows: "1000" }, "maxRows", 1000],
    [{ maxResultBytes: "1048576" }, "maxResultBytes", 1_048_576],
  ] as const)("%o → %s = %d", (entries, field, expected) => {
    expect(resolveOptions(raw(entries)).options[field]).toBe(expected);
  });

  test.each([
    { poolSize: "0" },
    { poolSize: "101" },
    { poolSize: "abc" },
    { poolSize: "1.5" },
    { poolSize: "" },
    { poolSize: "-3" },
    { connectTimeout: "1e9" },
    { maxRows: "0" },
  ])("%o is refused with CONFIG_INVALID naming the key, not the value", (entries) => {
    const error = errorOf(entries);
    const [key] = Object.keys(entries);
    expect(error.code).toBe("CONFIG_INVALID");
    expect(error.message).toContain(`"${key}"`);
    expect(error.message).toContain("position");
  });

  test("refuses two aliases of the same option", () => {
    expect(errorOf({ poolSize: "4", connectionLimit: "5" }).message).toContain("connectionLimit");
  });

  test.each(["1", "2"])("poolSize %s is accepted with a warning: no room for interactive transactions", (size) => {
    const { options, warnings } = resolveOptions(raw({ poolSize: size }));
    expect(options.poolSize).toBe(Number(size));
    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toContain("poolSize");
    expect(warnings[0]).toContain("interactive transactions");
  });

  test("poolSize 3 leaves one interactive transaction and warns about nothing", () => {
    expect(resolveOptions(raw({ poolSize: "3" })).warnings).toEqual([]);
  });
});

describe("resolveOptions: timezone and booleans", () => {
  test.each([
    ["local", "local"],
    ["utc", "utc"],
    ["UTC", "utc"],
    ["Z", "utc"],
    ["+02:00", "+02:00"],
    ["-05:30", "-05:30"],
  ])("timezone=%s → %s", (value, expected) => {
    expect<string>(resolveOptions(raw({ timezone: value })).options.timezone).toBe(expected);
  });

  test.each(["Europe/Paris", "+2", "+25:00", "-00:60"])("timezone=%s is refused", (value) => {
    expect(errorOf({ timezone: value }).code).toBe("CONFIG_INVALID");
  });

  test.each([
    ["true", true],
    ["1", true],
    ["false", false],
    ["0", false],
  ])("allowCleartextPassword=%s → %s", (value, expected) => {
    expect(resolveOptions(raw({ allowCleartextPassword: value })).options.allowCleartextPassword).toBe(expected);
  });

  test("allowCleartextPassword=maybe is refused", () => {
    expect(errorOf({ allowCleartextPassword: "maybe" }).code).toBe("CONFIG_INVALID");
  });
});

describe("resolveOptions: TLS settings", () => {
  test.each([
    ["sslmode", "disable", "disable"],
    ["sslmode", "allow", "allow"],
    ["sslmode", "prefer", "prefer"],
    ["sslmode", "require", "require"],
    ["sslmode", "verify-ca", "verify-ca"],
    ["sslmode", "VERIFY-FULL", "verify-full"],
    ["ssl-mode", "DISABLED", "disable"],
    ["ssl-mode", "PREFERRED", "prefer"],
    ["ssl-mode", "REQUIRED", "require"],
    ["ssl-mode", "VERIFY_CA", "verify-ca"],
    ["ssl_mode", "VERIFY_IDENTITY", "verify-full"],
    ["ssl", "true", "verify-full"],
    ["ssl", "1", "verify-full"],
    ["ssl", "false", "disable"],
    ["ssl", "0", "disable"],
    ["ssl", '{"rejectUnauthorized":false}', "require"],
    ["ssl", '{"rejectUnauthorized":true}', "verify-full"],
    ["ssl", "{}", "verify-full"],
  ])("%s=%s → %s", (key, value, expected) => {
    expect(resolveOptions(raw({ [key]: value })).options.sslmode).toBe(expected as "require");
  });

  test.each([
    { sslmode: "bogus" },
    { ssl: "maybe" },
    { ssl: '{"ca":"x"}' },
    { ssl: '{"rejectUnauthorized":"no"}' },
    { ssl: "[1]" },
    { sslmode: "require", ssl: "true" },
  ])("%o is refused", (entries) => {
    expect(errorOf(entries).code).toBe("CONFIG_INVALID");
  });

  test.each([
    ["certs/ca.pem", { kind: "file", path: "certs/ca.pem" }],
    ["certs\\ca.pem", { kind: "file", path: "certs/ca.pem" }],
    ["./ca.pem", { kind: "file", path: "ca.pem" }],
    ["system", { kind: "system" }],
  ])("sslrootcert=%s → %o", (value, expected) => {
    expect(resolveOptions(raw({ sslrootcert: value })).options.rootCert).toEqual(expected as never);
  });

  test.each([
    "../ca.pem",
    "certs/../../ca.pem",
    "/etc/ssl/ca.pem",
    "C:\\certs\\ca.pem",
    "\\\\share\\ca.pem",
    "",
    ".",
    "./",
    "certs/.",
    "certs\u0000x",
    "ca\n.pem",
  ])("sslrootcert=%s is refused (relative to the resource, no '..')", (value) => {
    expect(errorOf({ sslrootcert: value }).code).toBe("CONFIG_INVALID");
  });
});

describe("resolveOptions: unknown options", () => {
  test("ignores them with one warning that names a known key, and only the position of an unknown one", () => {
    const { warnings } = resolveOptions(
      raw({ multipleStatements: "true", charset: "latin1", namedPlaceholders: SENTINEL, foo: SENTINEL }),
    );

    expect(warnings).toHaveLength(4);
    expect(warnings.join("\n")).toContain('"multipleStatements"');
    expect(warnings.join("\n")).not.toContain('"foo"');
    expect(warnings.join("\n")).toContain("unknown option at position");
    expect(warnings.join("\n")).not.toContain(SENTINEL);
  });

  test("no error message repeats a value", () => {
    for (const entries of [
      { poolSize: SENTINEL },
      { timezone: SENTINEL },
      { ssl: SENTINEL },
      { sslrootcert: `../${SENTINEL}` },
    ]) {
      expect(errorOf(entries).message).not.toContain(SENTINEL);
    }
  });
});

describe("resolveOptions: charset", () => {
  test.each(["utf8mb4", "UTF8MB4", "Utf8mb4"])("charset=%s is accepted without a warning", (value) => {
    expect(resolveOptions(raw({ charset: value })).warnings).toEqual([]);
  });

  test.each(["utf8", "latin1", "utf8mb4_unicode_ci", ""])(
    "charset=%s is ignored with a warning that names utf8mb4",
    (value) => {
      expect(resolveOptions(raw({ charset: value })).warnings).toEqual([
        'ignored option "charset": the driver always uses utf8mb4',
      ]);
    },
  );

  test("the charset warning never repeats the value", () => {
    expect(resolveOptions(raw({ charset: SENTINEL })).warnings.join("\n")).not.toContain(SENTINEL);
  });
});
