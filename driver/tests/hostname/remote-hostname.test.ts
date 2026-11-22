// driver/tests/hostname/remote-hostname.test.ts
// A remote server reached by a real DNS name, not an address: the case of a hosted database.
// Run by tests/docker/hostname-tls.sh only, in a container on the compose bridge, where Docker's
// DNS resolves <service>.orvex-it.test (the test certificate names them; unnamed.orvex-it.test,
// an alias of mysql84, and unnamed-pg.orvex-it.test, an alias of postgres17, are left out of
// it). The host needs no /etc/hosts edit.

import { beforeAll, describe, expect, test } from "bun:test";
import { lookup } from "node:dns/promises";
import { CLEAR, connectPgUrl, PG_DATABASE, PG_SERVERS, SCRAM } from "../integration/pg-servers";
import {
  CA,
  connectAndPing,
  defaultUser,
  hostUrl,
  NATIVE,
  NO_TLS_SERVER,
  SHA2,
  TLS_SERVERS,
} from "../integration/servers";

const DOMAIN = "orvex-it.test";
const UNNAMED = `unnamed.${DOMAIN}`;
/** PostgreSQL upgrades to TLS through its own startup (SSLRequest): checked on its own name. */
const UNNAMED_PG = `unnamed-pg.${DOMAIN}`;

function nameOf(service: string): string {
  return `${service}.${DOMAIN}`;
}

function pgNameUrl(host: string, who = SCRAM, query = ""): string {
  const suffix = query === "" ? "" : `?${query}`;
  return `postgres://${who.user}:${encodeURIComponent(who.password)}@${host}:5432/${PG_DATABASE}${suffix}`;
}

async function codeOf(promise: Promise<unknown>): Promise<string> {
  try {
    await promise;
  } catch (error) {
    return String((error as { code?: unknown }).code);
  }
  return "connected";
}

beforeAll(async () => {
  try {
    await lookup(nameOf("mysql84"));
  } catch {
    throw new Error(`${nameOf("mysql84")} does not resolve: run driver/tests/docker/hostname-tls.sh`);
  }
});

describe.each(TLS_SERVERS)("$service by DNS name", (server) => {
  const host = nameOf(server.service);

  test("verify-full with the test CA accepts the name the certificate holds", async () => {
    expect((await connectAndPing(hostUrl(host, defaultUser(server), `sslmode=verify-full&${CA}`))).tls).toBe(true);
  });

  test("the default policy of a remote name is TLS verify-full: the system store refuses the test CA", async () => {
    expect(await codeOf(connectAndPing(hostUrl(host, defaultUser(server))))).toBe("TLS_CERT_INVALID");
  });
});

describe.each(PG_SERVERS)("$service by DNS name", (server) => {
  const host = nameOf(server.service);

  test("verify-full with the test CA accepts the name the certificate holds", async () => {
    const connection = await connectPgUrl(pgNameUrl(host, SCRAM, `sslmode=verify-full&${CA}`));
    try {
      expect(connection.tls).toBe(true);
    } finally {
      connection.close();
    }
  });

  test("the default policy of a remote name is TLS verify-full: the system store refuses the test CA", async () => {
    expect(await codeOf(connectPgUrl(pgNameUrl(host)))).toBe("TLS_CERT_INVALID");
  });

  test("a remote name in clear text is refused by the configuration (TLS_REQUIRED)", async () => {
    expect(await codeOf(connectPgUrl(pgNameUrl(host, CLEAR, "sslmode=disable")))).toBe("TLS_REQUIRED");
  });
});

describe("a name the certificate does not hold", () => {
  test("resolves to mysql84, like its own name", async () => {
    expect((await lookup(UNNAMED)).address).toBe((await lookup(nameOf("mysql84"))).address);
  });

  test("verify-full refuses it (TLS_CERT_INVALID)", async () => {
    expect(await codeOf(connectAndPing(hostUrl(UNNAMED, SHA2, `sslmode=verify-full&${CA}`)))).toBe("TLS_CERT_INVALID");
  });

  test("verify-ca checks the chain only and accepts it", async () => {
    expect((await connectAndPing(hostUrl(UNNAMED, SHA2, `sslmode=verify-ca&${CA}`))).tls).toBe(true);
  });
});

describe("a PostgreSQL name the certificate does not hold", () => {
  test("resolves to postgres17, like its own name", async () => {
    expect((await lookup(UNNAMED_PG)).address).toBe((await lookup(nameOf("postgres17"))).address);
  });

  test("verify-full refuses it (TLS_CERT_INVALID)", async () => {
    expect(await codeOf(connectPgUrl(pgNameUrl(UNNAMED_PG, SCRAM, `sslmode=verify-full&${CA}`)))).toBe(
      "TLS_CERT_INVALID",
    );
  });

  test("verify-ca checks the chain only and accepts it", async () => {
    const connection = await connectPgUrl(pgNameUrl(UNNAMED_PG, SCRAM, `sslmode=verify-ca&${CA}`));
    try {
      expect(connection.tls).toBe(true);
    } finally {
      connection.close();
    }
  });
});

describe("a remote name requires TLS", () => {
  const host = nameOf(NO_TLS_SERVER.service);

  test("a server without TLS: TLS_UNAVAILABLE, never clear text", async () => {
    expect(await codeOf(connectAndPing(hostUrl(host, NATIVE)))).toBe("TLS_UNAVAILABLE");
  });

  test("sslmode=disable: refused by the configuration (TLS_REQUIRED)", async () => {
    expect(await codeOf(connectAndPing(hostUrl(host, NATIVE, "sslmode=disable")))).toBe("TLS_REQUIRED");
  });
});
