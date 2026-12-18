// driver/tests/unit/config/connection-string.test.ts

import { describe, expect, test } from "bun:test";
import { inspect } from "node:util";
import { type ParsedConnection, parseConnectionString } from "../../../src/config/connection-string";
import { DriverError } from "../../../src/protocol/envelope";

const SENTINEL = "S3ntinel-Pa55";

type Expected = {
  dialect: "mysql" | "postgres";
  scheme: ParsedConnection["scheme"];
  endpoint: ParsedConnection["endpoint"];
  user: string;
  database: string | null;
  password: string;
  options?: Record<string, string>;
};

function tcp(host: string, port: number): ParsedConnection["endpoint"] {
  return { kind: "tcp", host, port };
}

function socket(path: string, port: number): ParsedConnection["endpoint"] {
  return { kind: "socket", path, port };
}

function optionsOf(parsed: ParsedConnection): Record<string, string> {
  return Object.fromEntries([...parsed.options.values()].map((option) => [option.key, option.value]));
}

function catchError(raw: string): DriverError {
  try {
    parseConnectionString(raw);
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected parseConnectionString to throw");
}

// ─── Valid strings ───

const VALID: ReadonlyArray<readonly [string, Expected]> = [
  [
    "mysql://root:pw@localhost:3306/es_extended",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es_extended",
      password: "pw",
    },
  ],
  [
    "mysql://root@localhost/es",
    { dialect: "mysql", scheme: "mysql", endpoint: tcp("localhost", 3306), user: "root", database: "es", password: "" },
  ],
  [
    "mysql://root:pw@127.0.0.1/es",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("127.0.0.1", 3306),
      user: "root",
      database: "es",
      password: "pw",
    },
  ],
  [
    "mariadb://root:pw@db.example.com:3307/qbcore",
    {
      dialect: "mysql",
      scheme: "mariadb",
      endpoint: tcp("db.example.com", 3307),
      user: "root",
      database: "qbcore",
      password: "pw",
    },
  ],
  [
    "postgres://app:pw@pg.example.com/game",
    {
      dialect: "postgres",
      scheme: "postgres",
      endpoint: tcp("pg.example.com", 5432),
      user: "app",
      database: "game",
      password: "pw",
    },
  ],
  [
    "postgresql://app:pw@pg.example.com:6543/game",
    {
      dialect: "postgres",
      scheme: "postgresql",
      endpoint: tcp("pg.example.com", 6543),
      user: "app",
      database: "game",
      password: "pw",
    },
  ],
  [
    "MySQL://root:pw@LOCALHOST/es",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "pw",
    },
  ],
  [
    "mysql://root:p%40ss%3Aw%2Fd@localhost/es",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "p@ss:w/d",
    },
  ],
  [
    "mysql://us%40er:pw@localhost/es",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "us@er",
      database: "es",
      password: "pw",
    },
  ],
  [
    "mysql://root:p@ss@localhost/es",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "p@ss",
    },
  ],
  [
    "mysql://root:a/b#c@localhost/es",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "a/b#c",
    },
  ],
  [
    "mysql://root:pw@[::1]:3306/es",
    { dialect: "mysql", scheme: "mysql", endpoint: tcp("::1", 3306), user: "root", database: "es", password: "pw" },
  ],
  [
    "mysql://root:pw@[0:0:0:0:0:0:0:1]/es",
    { dialect: "mysql", scheme: "mysql", endpoint: tcp("::1", 3306), user: "root", database: "es", password: "pw" },
  ],
  [
    "postgres://app:pw@[2001:DB8::10]:5433/game",
    {
      dialect: "postgres",
      scheme: "postgres",
      endpoint: tcp("2001:db8::10", 5433),
      user: "app",
      database: "game",
      password: "pw",
    },
  ],
  [
    "mysql://root:pw@localhost/es?socketPath=/var/run/mysqld/mysqld.sock",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: socket("/var/run/mysqld/mysqld.sock", 3306),
      user: "root",
      database: "es",
      password: "pw",
    },
  ],
  [
    "postgres://app:pw@/game?host=/var/run/postgresql",
    {
      dialect: "postgres",
      scheme: "postgres",
      endpoint: socket("/var/run/postgresql", 5432),
      user: "app",
      database: "game",
      password: "pw",
    },
  ],
  [
    "mysql://root:pw@/es",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "pw",
    },
  ],
  [
    "mysql://root:pw@localhost",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: null,
      password: "pw",
    },
  ],
  [
    "mysql://root:pw@localhost/",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: null,
      password: "pw",
    },
  ],
  [
    "mysql://root:pw@localhost/my%20db",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "my db",
      password: "pw",
    },
  ],
  [
    "postgres://app:@pg.example.com/game",
    {
      dialect: "postgres",
      scheme: "postgres",
      endpoint: tcp("pg.example.com", 5432),
      user: "app",
      database: "game",
      password: "",
    },
  ],
  [
    "mysql://root:pw@localhost/es?charset=utf8mb4&sslmode=require",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "pw",
      options: { charset: "utf8mb4", sslmode: "require" },
    },
  ],
  [
    "mysql://root:pw@localhost/es?sslrootcert=certs%2Fca.pem",
    {
      dialect: "mysql",
      scheme: "mysql",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "pw",
      options: { sslrootcert: "certs/ca.pem" },
    },
  ],
  [
    "user=root;password=pw;host=localhost;port=3306;database=es",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "pw",
    },
  ],
  [
    "server=10.0.0.5;uid=root;pwd=pw;db=es",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("10.0.0.5", 3306),
      user: "root",
      database: "es",
      password: "pw",
    },
  ],
  [
    "Data Source=db.lan;User Id=root;Pass=pw;Initial Catalog=es",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("db.lan", 3306),
      user: "root",
      database: "es",
      password: "pw",
    },
  ],
  [
    "host=localhost;user=root;password=;database=es",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      password: "",
    },
  ],
  [
    "userid=root;password=a=b;host=h;database=es",
    { dialect: "mysql", scheme: "keyvalue", endpoint: tcp("h", 3306), user: "root", database: "es", password: "a=b" },
  ],
  [
    " user = root ; password = pw ; host = localhost ; database = es ;",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      // The password is taken as written, spaces included, as oxmysql does.
      password: " pw ",
    },
  ],
  [
    "user=root;host=localhost;database=es;password= pw  ",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("localhost", 3306),
      user: "root",
      database: "es",
      // Current behavior: as the last key without a final ';', the password loses its trailing
      // spaces (the whole string is trimmed first). Its leading space is kept.
      password: " pw",
    },
  ],
  [
    "host=/var/run/mysqld/mysqld.sock;user=root;database=es",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: socket("/var/run/mysqld/mysqld.sock", 3306),
      user: "root",
      database: "es",
      password: "",
    },
  ],
  [
    "user=root;host=localhost;database=es;socketPath=/tmp/mysql.sock",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: socket("/tmp/mysql.sock", 3306),
      user: "root",
      database: "es",
      password: "",
    },
  ],
  [
    "username=root;address=127.0.0.1;dbname=es",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("127.0.0.1", 3306),
      user: "root",
      database: "es",
      password: "",
    },
  ],
  [
    "User Name=root;DataSource=h;Database=es",
    { dialect: "mysql", scheme: "keyvalue", endpoint: tcp("h", 3306), user: "root", database: "es", password: "" },
  ],
  [
    "addr=h;user=root;database=es;port=3307",
    { dialect: "mysql", scheme: "keyvalue", endpoint: tcp("h", 3307), user: "root", database: "es", password: "" },
  ],
  [
    "host=h;user=root;database=es;sslmode=verify-ca;multipleStatements=true",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("h", 3306),
      user: "root",
      database: "es",
      password: "",
      options: { sslmode: "verify-ca", multipleStatements: "true" },
    },
  ],
  [
    "user=root;host=[::1];database=es",
    { dialect: "mysql", scheme: "keyvalue", endpoint: tcp("::1", 3306), user: "root", database: "es", password: "" },
  ],
  [
    "user=root;host=::1;database=es",
    { dialect: "mysql", scheme: "keyvalue", endpoint: tcp("::1", 3306), user: "root", database: "es", password: "" },
  ],
  [
    "ip=10.0.0.5;user=root;password=x;database=es",
    {
      dialect: "mysql",
      scheme: "keyvalue",
      endpoint: tcp("10.0.0.5", 3306),
      user: "root",
      database: "es",
      password: "x",
    },
  ],
  [
    "Hostname=db.lan;user=root;database=es",
    { dialect: "mysql", scheme: "keyvalue", endpoint: tcp("db.lan", 3306), user: "root", database: "es", password: "" },
  ],
];

describe("parseConnectionString: valid strings", () => {
  test.each(VALID)("%s", (raw, expected) => {
    const parsed = parseConnectionString(raw);

    expect(parsed.dialect).toBe(expected.dialect);
    expect(parsed.scheme).toBe(expected.scheme);
    expect(parsed.endpoint).toEqual(expected.endpoint);
    expect(parsed.user).toBe(expected.user);
    expect(parsed.database).toBe(expected.database);
    expect(parsed.password()).toBe(expected.password);
    expect(optionsOf(parsed)).toEqual(expected.options ?? {});
  });

  test("keeps the option keys case-insensitive but remembers how they were written", () => {
    const parsed = parseConnectionString("mysql://root@localhost/es?PoolSize=4");
    expect(parsed.options.get("poolsize")).toMatchObject({ key: "PoolSize", value: "4" });
  });

  test("records the 1-based position of each option key", () => {
    const raw = "user=root;host=h;poolSize=4";
    const parsed = parseConnectionString(raw);
    expect(parsed.options.get("poolsize")?.position).toBe(raw.indexOf("poolSize") + 1);
  });
});

// ─── Secrets ───

describe("parseConnectionString: warnings", () => {
  test("warns, by key name only, that a remote host is ignored when a socket path is given", () => {
    for (const raw of [
      "user=root;host=db.lan;socketPath=/tmp/mysql.sock",
      "mysql://root@db.lan/es?socketPath=/tmp/mysql.sock",
    ]) {
      const parsed = parseConnectionString(raw);
      expect(parsed.endpoint).toEqual(socket("/tmp/mysql.sock", 3306));
      expect(parsed.warnings).toEqual([expect.stringContaining("socketPath")]);
      expect(parsed.warnings.join()).not.toContain("db.lan");
    }
  });

  test("accepts the local Windows named pipe spelling //./pipe/name", () => {
    expect(parseConnectionString("user=root;socketPath=//./pipe/MySQL").endpoint).toEqual(
      socket("//./pipe/MySQL", 3306),
    );
  });

  test("accepts a single pipe name that holds dots or dashes", () => {
    expect(parseConnectionString("user=root;socketPath=//./pipe/MySQL.8-4_a").endpoint).toEqual(
      socket("//./pipe/MySQL.8-4_a", 3306),
    );
    expect(parseConnectionString("postgres://u:p@/db?host=//./pipe/pg").endpoint).toEqual(socket("//./pipe/pg", 5432));
  });

  test("warns, by key name only, that host=/path is ignored next to socketPath", () => {
    const parsed = parseConnectionString("user=root;host=/var/run/a.sock;socketPath=/var/run/b.sock");
    expect(parsed.endpoint).toEqual(socket("/var/run/b.sock", 3306));
    expect(parsed.warnings).toEqual([expect.stringContaining("socketPath")]);
    expect(parsed.warnings.join()).not.toContain("a.sock");
  });

  test("does not warn for a local host next to a socket path", () => {
    expect(parseConnectionString("user=root;host=localhost;socketPath=/tmp/mysql.sock").warnings).toEqual([]);
  });

  test("has no warning for a plain string", () => {
    expect(parseConnectionString("mysql://root@db.lan/es").warnings).toEqual([]);
  });
});

describe("parseConnectionString: a '?' left unencoded in a URL password", () => {
  const HINT = "%3F";

  test.each([
    `mysql://root:${SENTINEL}?x${SENTINEL}@db.lan/es`,
    `mysql://root:${SENTINEL}@x?${SENTINEL}@db.lan/es`,
    `postgres://app:1234?${SENTINEL}@db.lan/game`,
  ])("the refusal of %p tells to write it %%3F, never the value", (raw) => {
    const error = catchError(raw);
    expect(error.code).toBe("CONFIG_INVALID");
    expect(error.message.startsWith("invalid connection string")).toBe(true);
    expect(error.message).toContain(HINT);
    expect(error.message).not.toContain(SENTINEL);
    expect(error.message).not.toContain("db.lan");
  });

  test("a refusal with no '@' after the '?' gets no such hint", () => {
    expect(catchError("mysql://root:pw@db.lan:x/es").message).not.toContain(HINT);
    expect(catchError("mysql://root:pw@db.lan/es?a").message).not.toContain(HINT);
  });

  test("warns, without any value, when an unknown option holds an '@'", () => {
    const parsed = parseConnectionString(`mysql://root:p@x?w=${SENTINEL}@db.lan/es`);
    expect(parsed.warnings).toEqual([expect.stringContaining(HINT)]);
    expect(parsed.warnings.join()).not.toContain(SENTINEL);
    expect(parsed.warnings.join()).not.toContain("db.lan");
  });

  test("does not warn for a known option whose value holds an '@'", () => {
    expect(parseConnectionString("mysql://root:pw@db.lan/es?sslrootcert=certs/a@b.pem").warnings).toEqual([]);
  });

  test("the key=value form is not concerned", () => {
    expect(parseConnectionString("user=root;password=a?b@c;host=db.lan").warnings).toEqual([]);
  });
});

describe("parseConnectionString: the password stays out of reach", () => {
  test("is not an enumerable value of the parsed connection", () => {
    const parsed = parseConnectionString(`mysql://root:${SENTINEL}@localhost/es`);

    expect(JSON.stringify(parsed)).not.toContain(SENTINEL);
    expect(inspect(parsed, { depth: 10, showHidden: true })).not.toContain(SENTINEL);
    expect(parsed.password()).toBe(SENTINEL);
  });

  test("is not kept from a key=value string either", () => {
    const parsed = parseConnectionString(`user=root;pwd=${SENTINEL};host=localhost;database=es`);
    expect(inspect(parsed, { depth: 10, showHidden: true })).not.toContain(SENTINEL);
  });
});

// ─── Invalid strings ───

const INVALID: ReadonlyArray<readonly [string, string, string]> = [
  ["redis://root:pw@localhost/es", "CONFIG_INVALID", "scheme"],
  ["mysql://root:pw@localhost:99999/es", "CONFIG_INVALID", "port"],
  ["mysql://root:pw@localhost:abc/es", "CONFIG_INVALID", "port"],
  ["mysql://root:pw@localhost:/es", "CONFIG_INVALID", "port"],
  ["mysql://root:pw@h1,h2/es", "CONFIG_INVALID", "host"],
  ["mysql://root:p%zz@localhost/es", "CONFIG_INVALID", "password"],
  ["mysql://:pw@localhost/es", "CONFIG_INVALID", "user"],
  ["mysql://localhost/es", "CONFIG_INVALID", "user"],
  ["mysql://root:pw@[::1/es", "CONFIG_INVALID", "host"],
  ["mysql://root:pw@[not-an-ip]/es", "CONFIG_INVALID", "host"],
  ["mysql://root:pw@ho st/es", "CONFIG_INVALID", "host"],
  ["mysql://root:pw@localhost/es/extra", "CONFIG_INVALID", "database"],
  ["mysql://u:p@db.lan/game@x", "CONFIG_INVALID", "percent-encode"],
  ["mysql://u:p@ss/w@db.lan/es", "CONFIG_INVALID", "percent-encode"],
  ["uid=a;uid=b;host=h", "CONFIG_INVALID", 'duplicate key "uid"'],
  ["user=root;pwd=a;Pwd=b;host=h", "CONFIG_INVALID", 'duplicate key "Pwd"'],
  ["mysql://root:pw@localhost/es?sslmode", "CONFIG_INVALID", "sslmode"],
  ["mysql://root:pw@localhost/es?a=1&A=2", "CONFIG_INVALID", "duplicate"],
  ["mysql://root:pw@localhost/es?password=x", "CONFIG_INVALID", "password"],
  ["mysql://root:pw@localhost/es?host=db.lan", "CONFIG_INVALID", "host"],
  ["mysql://root:pw@localhost/es?socketPath=relative.sock", "CONFIG_INVALID", "socketPath"],
  ["mysql://root:pw@localhost/es?socketPath=//10.0.0.5/pipe/MySQL", "CONFIG_INVALID", "remote"],
  ["user=root;socketPath=//dbhost/pipe/MySQL", "CONFIG_INVALID", "remote"],
  ["user=root;socketPath=///dbhost/pipe/MySQL", "CONFIG_INVALID", "remote"],
  ["postgres://u:p@/db?host=//10.0.0.5/pipe/x", "CONFIG_INVALID", "remote"],
  ["user=root;socketPath=/tmp/a\\b.sock", "CONFIG_INVALID", "socketPath"],
  ["user=root;socketPath=//./pipe/../UNC/dbhost/pipe/MySQL", "CONFIG_INVALID", "named pipe"],
  ["postgres://u:p@/db?host=//./pipe/../UNC/10.0.0.5/pipe/x", "CONFIG_INVALID", "named pipe"],
  ["mysql://root:pw@localhost/es?socketPath=//./pipe/../UNC/dbhost/pipe/MySQL", "CONFIG_INVALID", "named pipe"],
  ["mysql://root:pw@localhost/es?socketPath=//./pipe/%2e%2e/UNC/dbhost/pipe/MySQL", "CONFIG_INVALID", "named pipe"],
  [
    "mysql://root:pw@localhost/es?socketPath=//./pipe/%2E%2E%2FUNC%2Fdbhost%2Fpipe%2FMySQL",
    "CONFIG_INVALID",
    "named pipe",
  ],
  ["mysql://root:pw@localhost/es?socketPath=//./pipe/..%2FUNC%2Fdbhost%2Fpipe%2FMySQL", "CONFIG_INVALID", "named pipe"],
  ["mysql://root:pw@localhost/es?socketPath=//./pipe/%252e%252e%252FUNC%252Fdbhost", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/%2e%2e%2fUNC%2fdbhost%2fpipe%2fMySQL", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/%5cUNC", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./PIPE/../UNC/dbhost/pipe/MySQL", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./Pipe/MySQL/../../UNC/dbhost/pipe/x", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/MySQL/", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/MySQL/..", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe//MySQL", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/.", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/..", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/. .", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/My%zzSQL", "CONFIG_INVALID", "named pipe"],
  ["user=root;socketPath=//./pipe/../pipe/MySQL", "CONFIG_INVALID", "named pipe"],
  ["host=localhost;database=es", "CONFIG_INVALID", "user"],
  ["user=root;garbage;host=h", "CONFIG_INVALID", "'='"],
  ["user=root;uid=admin;host=h", "CONFIG_INVALID", "duplicate"],
  ["user=root;host=h;port=0", "CONFIG_INVALID", "port"],
  ["user=root;host=a b;port=1", "CONFIG_INVALID", "host"],
  ["user=root;=x;host=h", "CONFIG_INVALID", "key"],
  ["just some text", "CONFIG_INVALID", "URL"],
  ["", "CONFIG_MISSING", "empty"],
  ["   ", "CONFIG_MISSING", "empty"],
];

describe("parseConnectionString: invalid strings", () => {
  test.each(INVALID)("%s → %s", (raw, code, fragment) => {
    const error = catchError(raw);
    expect(error.code).toBe(code as DriverError["code"]);
    expect(error.message).toContain(fragment);
    expect(error.message.startsWith("invalid connection string") || code === "CONFIG_MISSING").toBe(true);
  });

  test("names the position of the faulty part", () => {
    const raw = "user=root;host=h;port=x";
    expect(catchError(raw).message).toContain(`position ${raw.indexOf("port") + 1}`);
  });

  test("never repeats a value, only keys and positions", () => {
    const raws = [
      `mysql://root:${SENTINEL}@localhost:${SENTINEL}/es`,
      `mysql://root:${SENTINEL}%zz@localhost/es`,
      `mysql://root:${SENTINEL}@localhost/es/${SENTINEL}`,
      `mysql://root:${SENTINEL}@[${SENTINEL}]/es`,
      `mysql://root:${SENTINEL}@localhost/es?password=${SENTINEL}`,
      `mysql://root:${SENTINEL}@localhost/es?${SENTINEL}`,
      `user=root;pwd=${SENTINEL};host=h;port=${SENTINEL}`,
      `user=root;pwd=${SENTINEL};pwd=${SENTINEL};host=h`,
      `mysql://root:${SENTINEL}@db.lan/es@${SENTINEL}`,
      `user=root;${SENTINEL};host=h`,
      `user=root;socketPath=//./pipe/../UNC/${SENTINEL}/pipe/x`,
      `mysql://root:pw@localhost/es?socketPath=//./pipe/%2e%2e%2f${SENTINEL}`,
      `${SENTINEL}://root:${SENTINEL}@h/es`,
      SENTINEL,
    ];
    for (const raw of raws) {
      const error = catchError(raw);
      expect(error.message).not.toContain(SENTINEL);
      expect(JSON.stringify(error.toEnvelope())).not.toContain(SENTINEL);
      expect(inspect(error, { depth: 10 })).not.toContain(SENTINEL);
    }
  });
});

describe("parseConnectionString: control characters", () => {
  test.each([
    ["postgres://ad%00replication=database@localhost/game", "user"],
    ["postgres://app%0a@localhost/game", "user"],
    ["postgres://app@localhost/ga%00me", "database"],
    ["user=ro\u0001ot;host=localhost", "user"],
    ["user=root;host=localhost;database=g\u0000x", "database"],
    [`postgres://app:${SENTINEL}%00options@localhost/game`, "password"],
  ])("%p is CONFIG_INVALID naming the %s, never the value", (raw, field) => {
    const error = catchError(raw);
    expect(error.code).toBe("CONFIG_INVALID");
    expect(error.message).toContain(field);
    expect(error.message).not.toContain(SENTINEL);
    expect(error.message).not.toContain("replication");
  });

  test("a password may hold other control characters, only NUL is refused", () => {
    expect(parseConnectionString("postgres://app:a%09b@localhost/game").password()).toBe("a\tb");
  });
});
