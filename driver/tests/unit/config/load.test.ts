// driver/tests/unit/config/load.test.ts

import { describe, expect, test } from "bun:test";
import { inspect } from "node:util";
import { type ConfigResult, loadDriverConfig, reportConfig, requireConfig } from "../../../src/config/load";
import { DEFAULT_SETTINGS } from "../../../src/config/settings";
import type { Logger } from "../../../src/fivem/log";

const SENTINEL = "S3ntinel-Pa55";

function convars(values: Record<string, string>): (name: string) => string {
  return (name) => values[name] ?? "";
}

function captureLogger(): Logger & { lines: string[] } {
  const lines: string[] = [];
  return {
    lines,
    warn: (message) => lines.push(`warn ${message}`),
    error: (message) => lines.push(`error ${message}`),
  };
}

function expectError(result: ConfigResult, code: string): string {
  if (result.ok) throw new Error("expected a config error");
  expect(result.error.code).toBe(code as never);
  return result.error.message;
}

const AUTHORITY = "scheme://user:password@host:port/database";

describe("loadDriverConfig: convar sources", () => {
  test("both convars empty → CONFIG_MISSING naming both convars", () => {
    const message = expectError(loadDriverConfig(convars({})), "CONFIG_MISSING");
    expect(message).toContain("orvex_connection_string");
    expect(message).toContain("mysql_connection_string");
  });

  test("whitespace-only convars count as empty", () => {
    expectError(
      loadDriverConfig(convars({ orvex_connection_string: "  ", mysql_connection_string: "\t" })),
      "CONFIG_MISSING",
    );
  });

  test("reads orvex_connection_string first", () => {
    const result = loadDriverConfig(
      convars({
        orvex_connection_string: "postgres://app:pw@localhost/game",
        mysql_connection_string: "mysql://root@localhost/es",
      }),
    );
    if (!result.ok) throw result.error;
    expect(result.config.source).toBe("orvex_connection_string");
    expect(result.config.connection.dialect).toBe("postgres");
  });

  test("falls back to mysql_connection_string", () => {
    const result = loadDriverConfig(convars({ mysql_connection_string: "user=root;host=localhost;database=es" }));
    if (!result.ok) throw result.error;
    expect(result.config.source).toBe("mysql_connection_string");
    expect(result.config.connection.dialect).toBe("mysql");
  });

  test("an invalid string is a CONFIG_INVALID that names the convar", () => {
    const message = expectError(loadDriverConfig(convars({ orvex_connection_string: "redis://x" })), "CONFIG_INVALID");
    expect(message).toContain("orvex_connection_string");
  });
});

describe("loadDriverConfig: TLS policy", () => {
  test("a local host connects without TLS by default", () => {
    const result = loadDriverConfig(convars({ orvex_connection_string: "mysql://root@127.0.0.1/es" }));
    if (!result.ok) throw result.error;
    expect(result.config.tls).toEqual({ mode: "none", local: true, verified: false, peerCheck: "loopback" });
  });

  test("a remote host verifies the full certificate by default", () => {
    const result = loadDriverConfig(convars({ orvex_connection_string: "mysql://root@db.example.com/es" }));
    if (!result.ok) throw result.error;
    expect(result.config.tls).toEqual({
      mode: "verify-full",
      local: false,
      verified: true,
      peerCheck: "none",
      rootCert: null,
    });
  });

  test("a remote host in clear text is refused with TLS_REQUIRED", () => {
    expectError(
      loadDriverConfig(convars({ orvex_connection_string: "mysql://root@10.0.0.5/es?sslmode=disable" })),
      "TLS_REQUIRED",
    );
  });

  test("the opt-out (require) is accepted with a warning", () => {
    const result = loadDriverConfig(convars({ orvex_connection_string: "mysql://root@10.0.0.5/es?ssl-mode=REQUIRED" }));
    if (!result.ok) throw result.error;
    expect(result.config.tls.mode).toBe("require");
    expect(result.warnings.some((warning) => warning.includes("sslmode=require"))).toBe(true);
  });

  test.each([
    "mysql://root@db.example.com/es?sslmode=verify-ca",
    "mysql://root@db.example.com/es?sslmode=verify-ca&sslrootcert=system",
  ])("verify-ca without a root certificate file is refused (%s)", (raw) => {
    const message = expectError(loadDriverConfig(convars({ orvex_connection_string: raw })), "CONFIG_INVALID");
    expect(message).toContain("orvex_connection_string");
    expect(message).toContain("sslrootcert");
  });

  test.each([
    ["postgres://app:pw@/game?host=/var/run/postgresql&port=5433", "port"],
    ["mysql://root@db.lan/es?pwd=s3cret-value", "pwd"],
    ["mysql://root@db.lan/es?dbname=other", "dbname"],
  ])("a connection field in the URL query points to the authority (%s)", (raw, key) => {
    const result = loadDriverConfig(convars({ orvex_connection_string: raw }));
    if (!result.ok) throw result.error;
    expect(result.warnings).toEqual([`ignored option "${key}": in a URL, write it in the authority (${AUTHORITY})`]);
    expect(result.warnings.join()).not.toContain("s3cret-value");
  });

  test("socket in the URL query points to socketPath= or host=/path", () => {
    const result = loadDriverConfig(convars({ orvex_connection_string: "mysql://root@db.lan/es?socket=/tmp/m.sock" }));
    if (!result.ok) throw result.error;
    expect(result.warnings).toEqual([
      'ignored option "socket": in a URL, give the socket path as socketPath=/path or host=/path',
    ]);
  });

  test("warns when a remote host is ignored for a socket path", () => {
    const result = loadDriverConfig(
      convars({ orvex_connection_string: "mysql://root@db.lan/es?socketPath=/tmp/mysql.sock" }),
    );
    if (!result.ok) throw result.error;
    expect(result.config.connection.endpoint.kind).toBe("socket");
    expect(result.warnings).toEqual([expect.stringContaining("socketPath")]);
  });
});

describe("loadDriverConfig: cleartext password needs verified TLS", () => {
  test.each([
    "postgres://app:pw@localhost/game?allowCleartextPassword=true",
    "postgres://app:pw@/game?host=/var/run/postgresql&allowCleartextPassword=true",
    "postgres://app:pw@db.example.com/game?sslmode=require&allowCleartextPassword=true",
  ])("%s → CONFIG_INVALID", (raw) => {
    const message = expectError(loadDriverConfig(convars({ orvex_connection_string: raw })), "CONFIG_INVALID");
    expect(message).toContain("allowCleartextPassword");
  });

  test.each([
    "postgres://app:pw@db.example.com/game?allowCleartextPassword=true",
    "postgres://app:pw@localhost/game?sslmode=verify-ca&sslrootcert=certs/ca.pem&allowCleartextPassword=true",
  ])("%s is accepted", (raw) => {
    const result = loadDriverConfig(convars({ orvex_connection_string: raw }));
    if (!result.ok) throw result.error;
    expect(result.config.options.allowCleartextPassword).toBe(true);
    expect(result.config.tls.verified).toBe(true);
  });
});

describe("loadDriverConfig: warnings survive an error", () => {
  test("keeps the ignored-option warning next to TLS_REQUIRED", () => {
    const result = loadDriverConfig(
      convars({ orvex_connection_string: "mysql://root@db.lan/es?charset=utf8&sslmode=disable" }),
    );
    expectError(result, "TLS_REQUIRED");
    expect(result.warnings).toEqual([expect.stringContaining('ignored option "charset"')]);
  });

  test("keeps the require warning next to an invalid settings convar", () => {
    const result = loadDriverConfig(
      convars({ orvex_connection_string: "mysql://root@db.lan/es?sslmode=require", orvex_boot_wait_ms: "x" }),
    );
    expectError(result, "CONFIG_INVALID");
    expect(result.warnings).toEqual([expect.stringContaining("sslmode=require")]);
  });
});

describe("loadDriverConfig: settings from convars", () => {
  test("uses the defaults when no convar is set", () => {
    const result = loadDriverConfig(convars({ orvex_connection_string: "mysql://root@localhost/es" }));
    if (!result.ok) throw result.error;
    expect(result.config.settings).toEqual(DEFAULT_SETTINGS);
    expect(result.config.settings).toEqual({
      queryTimeoutMs: 60_000,
      bootWaitMs: 60_000,
      transactionTimeoutMs: 30_000,
      isolationLevel: "READ COMMITTED",
      sessionsPerResource: 2,
      largeResultRows: 10_000,
    });
  });

  test.each([
    [{ orvex_query_timeout: "5000" }, "queryTimeoutMs", 5000],
    [{ orvex_query_timeout: "0" }, "queryTimeoutMs", 0],
    [{ orvex_query_timeout: "-1" }, "queryTimeoutMs", 0],
    [{ orvex_boot_wait_ms: "0" }, "bootWaitMs", 0],
    [{ orvex_boot_wait_ms: "120000" }, "bootWaitMs", 120_000],
    [{ orvex_transaction_timeout: "10000" }, "transactionTimeoutMs", 10_000],
    [{ orvex_large_result_rows: "1000" }, "largeResultRows", 1000],
    [{ orvex_large_result_rows: "0" }, "largeResultRows", 0],
    [{ orvex_large_result_rows: " 2500 " }, "largeResultRows", 2500],
    [{ orvex_transaction_isolation_level: "serializable" }, "isolationLevel", "SERIALIZABLE"],
    [{ orvex_transaction_isolation_level: "repeatable-read" }, "isolationLevel", "REPEATABLE READ"],
    [{ mysql_transaction_isolation_level: "1" }, "isolationLevel", "REPEATABLE READ"],
    [{ mysql_transaction_isolation_level: "2" }, "isolationLevel", "READ COMMITTED"],
    [{ mysql_transaction_isolation_level: "3" }, "isolationLevel", "READ UNCOMMITTED"],
    [{ mysql_transaction_isolation_level: "4" }, "isolationLevel", "SERIALIZABLE"],
    [
      { orvex_transaction_isolation_level: "READ_UNCOMMITTED", mysql_transaction_isolation_level: "4" },
      "isolationLevel",
      "READ UNCOMMITTED",
    ],
  ] as const)("%o → %s = %p", (values, field, expected) => {
    const result = loadDriverConfig(convars({ orvex_connection_string: "mysql://root@localhost/es", ...values }));
    if (!result.ok) throw result.error;
    expect(result.config.settings[field]).toBe(expected);
  });

  test.each([
    { orvex_query_timeout: "soon" },
    { orvex_boot_wait_ms: "-5" },
    { orvex_boot_wait_ms: "99999999" },
    { orvex_transaction_timeout: "0" },
    { orvex_transaction_timeout: "300001" },
    { orvex_transaction_isolation_level: "chaos" },
    { orvex_large_result_rows: "-1" },
    { orvex_large_result_rows: "many" },
    { orvex_large_result_rows: "10000001" },
    { orvex_transaction_isolation_level: "9" },
  ])("%o → CONFIG_INVALID naming the convar", (values) => {
    const [name] = Object.keys(values);
    const message = expectError(
      loadDriverConfig(convars({ orvex_connection_string: "mysql://root@localhost/es", ...values })),
      "CONFIG_INVALID",
    );
    expect(message).toContain(name as string);
  });
});

describe("loadDriverConfig: legacy convars behave as in oxmysql", () => {
  test.each(["0", "5", "9", "chaos"])(
    "mysql_transaction_isolation_level=%s falls back to READ COMMITTED with a warning",
    (value) => {
      const result = loadDriverConfig(
        convars({ orvex_connection_string: "mysql://root@localhost/es", mysql_transaction_isolation_level: value }),
      );
      if (!result.ok) throw result.error;
      expect(result.config.settings.isolationLevel).toBe("READ COMMITTED");
      expect(result.warnings).toEqual([expect.stringContaining("mysql_transaction_isolation_level")]);
    },
  );
});

// txAdmin's deployer writes mysql://user:password@host[:port]/db?charset=utf8mb4, without
// percent-encoding the password, and drops ":password" when it is empty.
describe("loadDriverConfig: the string a txAdmin recipe writes", () => {
  test.each([
    ["mysql://root:p@ss#w:rd&x@localhost/es_extended?charset=utf8mb4", "p@ss#w:rd&x", 3306],
    ["mysql://root:pa/ss@127.0.0.1:3307/es_extended?charset=utf8mb4", "pa/ss", 3307],
    ["mysql://root@localhost/es_extended?charset=utf8mb4", "", 3306],
  ])("%s connects with the exact password and no warning", (raw, password, port) => {
    const result = loadDriverConfig(convars({ orvex_connection_string: raw }));
    if (!result.ok) throw result.error;
    expect(result.warnings).toEqual([]);
    expect(result.config.connection.user).toBe("root");
    expect(result.config.connection.database).toBe("es_extended");
    expect(result.config.connection.password()).toBe(password);
    expect(result.config.connection.endpoint).toMatchObject({ kind: "tcp", port });
  });

  test("a password with '?' is refused with the %3F hint, without echoing it", () => {
    const result = loadDriverConfig(
      convars({ orvex_connection_string: `mysql://root:${SENTINEL}?x@localhost/es_extended?charset=utf8mb4` }),
    );
    const message = expectError(result, "CONFIG_INVALID");
    expect(message).toContain("%3F");
    expect(message).not.toContain(SENTINEL);
  });
});

describe("loadDriverConfig: query timeout", () => {
  test.each(["0", "-1"])("orvex_query_timeout=%s turns the timeout off with a warning", (value) => {
    const result = loadDriverConfig(
      convars({ orvex_connection_string: "mysql://root@localhost/es", orvex_query_timeout: value }),
    );
    if (!result.ok) throw result.error;
    expect(result.config.settings.queryTimeoutMs).toBe(0);
    expect(result.warnings).toEqual([expect.stringContaining("orvex_query_timeout")]);
  });
});

describe("loadDriverConfig: never throws", () => {
  test("turns a failing convar reader into INTERNAL_ERROR", () => {
    const original = new Error(`native exploded ${SENTINEL}`);
    const result = loadDriverConfig(() => {
      throw original;
    });
    const message = expectError(result, "INTERNAL_ERROR");
    expect(message).not.toContain(SENTINEL);
    // Kept for the console line of the bridge (type and stack frames only), never in the envelope.
    expect(result.ok ? undefined : result.error.cause).toBe(original);
    expect(JSON.stringify(result.ok ? null : result.error.toEnvelope())).not.toContain(SENTINEL);
  });
});

// ─── Sentinel: the password never reaches a message or a log ───

const LEAKY_STRINGS = [
  `mysql://root:${SENTINEL}@localhost/es`,
  `mysql://root:${SENTINEL}@db.example.com/es?sslmode=disable`,
  `mysql://root:${SENTINEL}@db.example.com/es?sslmode=require&multipleStatements=true`,
  `mysql://root:${SENTINEL}@localhost:${SENTINEL}/es`,
  `mysql://root:${SENTINEL}@localhost/es?poolSize=${SENTINEL}`,
  `mysql://root:${SENTINEL}%@localhost/es`,
  `user=root;password=${SENTINEL};host=localhost;database=es;charset=${SENTINEL}`,
  `user=root;password=${SENTINEL};password=${SENTINEL};host=localhost`,
  `postgres://app:${SENTINEL}@/game?host=relative/${SENTINEL}`,
  `mysql://root:${SENTINEL}@db.lan/es@${SENTINEL}`,
  `postgres://app:${SENTINEL}@localhost/game?allowCleartextPassword=true&charset=${SENTINEL}`,
  SENTINEL,
];

describe("sentinel", () => {
  test.each(LEAKY_STRINGS)("the password never appears in a result, a message or a log (%#)", (raw) => {
    for (const name of ["orvex_connection_string", "mysql_connection_string"]) {
      const result = loadDriverConfig(convars({ [name]: raw }));
      const logger = captureLogger();
      reportConfig(result, logger);

      expect(JSON.stringify(result)).not.toContain(SENTINEL);
      expect(inspect(result, { depth: 20, showHidden: true })).not.toContain(SENTINEL);
      expect(result.ok ? "" : JSON.stringify(result.error.toEnvelope())).not.toContain(SENTINEL);
      expect(logger.lines.join("\n")).not.toContain(SENTINEL);
    }
  });
});

describe("reportConfig", () => {
  test("logs each warning and the error once, with the OrvexORM code", () => {
    const logger = captureLogger();
    reportConfig(
      loadDriverConfig(convars({ orvex_connection_string: "mysql://root@db.lan/es?sslmode=disable" })),
      logger,
    );

    expect(logger.lines).toHaveLength(1);
    expect(logger.lines[0]).toStartWith("error TLS_REQUIRED: ");
  });

  test("logs the warnings of a valid config", () => {
    const logger = captureLogger();
    reportConfig(
      loadDriverConfig(convars({ orvex_connection_string: "mysql://root@localhost/es?charset=utf8" })),
      logger,
    );

    expect(logger.lines).toEqual([expect.stringContaining('warn ignored option "charset"')]);
  });

  test("is silent for a clean config", () => {
    const logger = captureLogger();
    reportConfig(loadDriverConfig(convars({ orvex_connection_string: "mysql://root@localhost/es" })), logger);
    expect(logger.lines).toEqual([]);
  });
});

describe("requireConfig", () => {
  test("returns the configuration when it is valid", () => {
    const result = loadDriverConfig(convars({ orvex_connection_string: "mysql://root@localhost/es" }));
    expect(requireConfig(result).connection.user).toBe("root");
  });

  test("throws the same CONFIG_MISSING on every call", () => {
    const result = loadDriverConfig(convars({}));
    expect(() => requireConfig(result)).toThrow(expect.objectContaining({ code: "CONFIG_MISSING" }));
    expect(() => requireConfig(result)).toThrow(expect.objectContaining({ code: "CONFIG_MISSING" }));
  });
});
