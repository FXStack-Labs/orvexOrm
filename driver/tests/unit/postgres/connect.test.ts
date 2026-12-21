// driver/tests/unit/postgres/connect.test.ts
// Opening a PostgreSQL connection against a scripted server: startup parameters (plan
// §3.3), authentication (md5, SCRAM, refusals), TLS negotiation and the server parameters
// the driver depends on.

import { afterEach, describe, expect, test } from "bun:test";
import { md5Response } from "../../../src/postgres/auth/md5";
import { connectPostgres } from "../../../src/postgres/connection";
import { serverTimeZone } from "../../../src/postgres/startup";
import { DriverError } from "../../../src/protocol/envelope";
import {
  acceptStartup,
  type FakePgClient,
  type FakePgServer,
  type PgScript,
  PROCESS_ID,
  pg,
  serverParameters,
  startFakePgServer,
  startupFields,
} from "../../support/fake-pg-server";
import { LOCAL_REQUIRE, PASSWORD, pgParams } from "../../support/pg-connect-params";

let server: FakePgServer | undefined;

afterEach(async () => {
  await server?.close();
  server = undefined;
});

async function serve(script: PgScript): Promise<number> {
  server = await startFakePgServer(script);
  return server.port;
}

async function failure(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a DriverError");
}

function finishStartup(client: FakePgClient, overrides: Record<string, string> = {}): void {
  client.sendRaw(
    Buffer.concat([pg.auth(0), serverParameters(overrides), pg.keyData(PROCESS_ID, Buffer.alloc(4)), pg.ready()]),
  );
}

describe("StartupMessage", () => {
  test("carries the session parameters of plan §3.3", async () => {
    let fields = new Map<string, string>();
    const port = await serve(async (client) => {
      fields = startupFields(await acceptStartup(client));
    });
    const connection = await connectPostgres(pgParams(port));
    connection.destroy();
    expect(fields.get("user")).toBe("app");
    expect(fields.get("database")).toBe("game");
    expect(fields.get("client_encoding")).toBe("UTF8");
    expect(fields.get("DateStyle")).toBe("ISO");
    expect(fields.get("TimeZone")).toBe("UTC");
    expect(fields.get("application_name")).toBe("orvexorm");
    expect(fields.get("extra_float_digits")).toBe("3");
    expect(fields.get("standard_conforming_strings")).toBe("on");
    expect(fields.get("options")).toBe(
      "-c statement_timeout=61000 -c lock_timeout=61000 -c idle_in_transaction_session_timeout=35000 " +
        "-c default_transaction_isolation=read\\ committed",
    );
    expect(connection.serverVersion).toBe("17.2");
    expect(connection.processId).toBe(PROCESS_ID);
    expect(connection.authMethod).toBe("trust");
  });

  test("omits the database when the connection string names none", async () => {
    let fields = new Map<string, string>();
    const port = await serve(async (client) => {
      fields = startupFields(await acceptStartup(client));
    });
    (await connectPostgres(pgParams(port, { database: null }))).destroy();
    expect(fields.has("database")).toBe(false);
  });

  test("TimeZone follows the timezone option (POSIX zones count west as positive)", () => {
    expect(serverTimeZone("utc")).toBe("UTC");
    expect(serverTimeZone("+02:00")).toBe("<+0200>-02:00");
    expect(serverTimeZone("-05:30")).toBe("<-0530>+05:30");
    expect(serverTimeZone("local")).toMatch(/^[A-Za-z_/+-]+/);
  });
});

describe("authentication", () => {
  test("md5: answers md5(md5(password + user) + salt)", async () => {
    let answer = "";
    const salt = Buffer.from([1, 2, 3, 4]);
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(pg.auth(5, salt));
      answer = (await client.read()).payload.toString("utf8");
      finishStartup(client);
    });
    const connection = await connectPostgres(pgParams(port));
    connection.destroy();
    expect(answer).toBe(`${md5Response("app", PASSWORD, salt)}\0`);
    expect(connection.authMethod).toBe("md5");
  });

  test("SCRAM with a forged server signature is AUTH_FAILED", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(pg.auth(10, Buffer.from("SCRAM-SHA-256\0\0")));
      const first = (await client.read()).payload;
      const clientNonce = /r=([^,]+)/.exec(first.toString("utf8"))?.[1] ?? "";
      client.sendRaw(pg.auth(11, Buffer.from(`r=${clientNonce}srv,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096`)));
      await client.read();
      client.sendRaw(pg.auth(12, Buffer.from("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=")));
    });
    expect((await failure(connectPostgres(pgParams(port)))).code).toBe("AUTH_FAILED");
  });

  // 2^31 PBKDF2 rounds would take hours, sync or async: finishing well under the
  // bound proves the count is refused before any hashing. No event-loop tick
  // counter: a refusal faster than one timer interval left it at 0 on CI.
  test("SCRAM with i = 2^31 is AUTH_FAILED at once, before any hashing", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(pg.auth(10, Buffer.from("SCRAM-SHA-256\0\0")));
      const first = (await client.read()).payload;
      const clientNonce = /r=([^,]+)/.exec(first.toString("utf8"))?.[1] ?? "";
      client.sendRaw(pg.auth(11, Buffer.from(`r=${clientNonce}srv,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=2147483648`)));
    });
    const started = performance.now();
    const error = await failure(connectPostgres(pgParams(port)));
    expect(error.code).toBe("AUTH_FAILED");
    expect(performance.now() - started).toBeLessThan(500);
  });

  test("AuthenticationOk right after the SCRAM proof, without SASLFinal, is AUTH_FAILED", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(pg.auth(10, Buffer.from("SCRAM-SHA-256\0\0")));
      const first = (await client.read()).payload;
      const clientNonce = /r=([^,]+)/.exec(first.toString("utf8"))?.[1] ?? "";
      client.sendRaw(pg.auth(11, Buffer.from(`r=${clientNonce}srv,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096`)));
      await client.read();
      finishStartup(client);
    });
    expect((await failure(connectPostgres(pgParams(port)))).code).toBe("AUTH_FAILED");
  });

  test("SASL without SCRAM-SHA-256 (PLUS only) is AUTH_UNSUPPORTED", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(pg.auth(10, Buffer.from("SCRAM-SHA-256-PLUS\0\0")));
    });
    expect((await failure(connectPostgres(pgParams(port)))).code).toBe("AUTH_UNSUPPORTED");
  });

  test("cleartext is refused without sending the password (no verified TLS)", async () => {
    let received = 0;
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.socket.on("data", (chunk) => {
        received += chunk.length;
      });
      client.sendRaw(pg.auth(3));
    });
    const error = await failure(connectPostgres(pgParams(port, { allowCleartextPassword: true })));
    expect(error.code).toBe("AUTH_UNSUPPORTED");
    expect(error.message).toContain("allowCleartextPassword");
    expect(received).toBe(0);
  });

  test("GSS is AUTH_UNSUPPORTED", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(pg.auth(7));
    });
    expect((await failure(connectPostgres(pgParams(port)))).code).toBe("AUTH_UNSUPPORTED");
  });

  test("a wrong password (28P01) is AUTH_FAILED and the message keeps the server text out", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(pg.error("28P01", 'password authentication failed for user "app"', "FATAL"));
    });
    const error = await failure(connectPostgres(pgParams(port)));
    expect(error.code).toBe("AUTH_FAILED");
    expect(error.message).not.toContain('"app"');
    expect(error.message).not.toContain(PASSWORD);
  });
});

describe("server parameters", () => {
  test.each([
    ["standard_conforming_strings off", { standard_conforming_strings: "off" }],
    ["client_encoding other than UTF8", { client_encoding: "SQL_ASCII" }],
  ])("%s → the connection is refused", async (_name, overrides) => {
    const port = await serve(async (client) => {
      await acceptStartup(client, overrides);
    });
    expect((await failure(connectPostgres(pgParams(port)))).code).toBe("CONNECT_FAILED");
  });

  test("a server older than PostgreSQL 14 is refused", async () => {
    const port = await serve(async (client) => {
      await acceptStartup(client, { server_version: "13.9" });
    });
    const error = await failure(connectPostgres(pgParams(port)));
    expect(error.code).toBe("CONNECT_FAILED");
    expect(error.message).toContain("14");
  });

  test("a server that never reports standard_conforming_strings is refused", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(Buffer.concat([pg.auth(0), pg.parameter("server_version", "17.0"), pg.ready()]));
    });
    expect((await failure(connectPostgres(pgParams(port)))).code).toBe("PROTOCOL_ERROR");
  });
});

describe("TLS negotiation", () => {
  test("a server answering N to the SSLRequest is TLS_UNAVAILABLE, nothing else sent", async () => {
    let extra = 0;
    const port = await serve(async (client) => {
      client.socket.on("data", (chunk) => {
        extra += chunk.length;
      });
      client.sendRaw(Buffer.from("N"));
    });
    const error = await failure(connectPostgres(pgParams(port, { tls: LOCAL_REQUIRE })));
    expect(error.code).toBe("TLS_UNAVAILABLE");
    expect(extra).toBe(0);
  });

  test("bytes injected right after S are a PROTOCOL_ERROR", async () => {
    const port = await serve(async (client) => {
      client.sendRaw(Buffer.concat([Buffer.from("S"), pg.auth(0)]));
    });
    const error = await failure(connectPostgres(pgParams(port, { tls: LOCAL_REQUIRE })));
    expect(error.code).toBe("PROTOCOL_ERROR");
  });

  test("a server that closes instead of answering the SSLRequest is CONNECT_FAILED", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.close();
    });
    const error = await failure(connectPostgres(pgParams(port, { tls: LOCAL_REQUIRE })));
    expect(error.code).toBe("CONNECT_FAILED");
  });

  test("an answer other than S or N is a PROTOCOL_ERROR", async () => {
    const port = await serve(async (client) => {
      client.sendRaw(Buffer.from("X"));
    });
    const error = await failure(connectPostgres(pgParams(port, { tls: LOCAL_REQUIRE })));
    expect(error.code).toBe("PROTOCOL_ERROR");
  });

  test("the first message is the SSLRequest when TLS is required", async () => {
    let first: Buffer = Buffer.alloc(0);
    const port = await serve(async (client) => {
      first = await client.readUntyped();
      client.sendRaw(Buffer.from("N"));
    });
    await failure(connectPostgres(pgParams(port, { tls: LOCAL_REQUIRE })));
    expect(first.readInt32BE(0)).toBe(80877103);
  });
});

describe("BackendKeyData", () => {
  // Protocol 3.0 (the version the driver asks for): the secret key is exactly 4 bytes.
  test("a secret key longer than 4 bytes is a protocol error, not a silently cut key", async () => {
    const port = await serve(async (client) => {
      await client.readUntyped();
      client.sendRaw(
        Buffer.concat([pg.auth(0), serverParameters(), pg.keyData(PROCESS_ID, Buffer.alloc(32)), pg.ready()]),
      );
    });
    const error = await failure(connectPostgres(pgParams(port)));
    expect(error.code).toBe("PROTOCOL_ERROR");
  });
});
