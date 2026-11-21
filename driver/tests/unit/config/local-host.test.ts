// driver/tests/unit/config/local-host.test.ts

import { describe, expect, test } from "bun:test";
import type { LookupAddress } from "node:dns";
import { createServer, connect as netConnect } from "node:net";
import {
  assertLoopbackPeer,
  createLoopbackLookup,
  isLocalHost,
  isLoopbackAddress,
  normalizeHost,
} from "../../../src/config/local-host";
import { DriverError } from "../../../src/protocol/envelope";

describe("normalizeHost", () => {
  test.each([
    ["LOCALHOST", "localhost"],
    ["Db.Example.COM", "db.example.com"],
    ["[::1]", "::1"],
    ["0:0:0:0:0:0:0:1", "::1"],
    ["[2001:DB8:0:0:0:0:0:10]", "2001:db8::10"],
    ["::ffff:127.0.0.1", "::ffff:7f00:1"],
    ["localhost.", "localhost."],
    ["127.0.0.1", "127.0.0.1"],
  ])("%s → %s", (raw, expected) => {
    expect(normalizeHost(raw)).toBe(expected);
  });
});

describe("isLocalHost", () => {
  test.each(["localhost", "LOCALHOST", "127.0.0.1", "::1", "[::1]", "0:0:0:0:0:0:0:1"])("%s is local", (host) => {
    expect(isLocalHost(host)).toBe(true);
  });

  test.each([
    "localhost.",
    "127.1",
    "127.0.0.2",
    "0.0.0.0",
    "::ffff:127.0.0.1",
    "::",
    "10.0.0.5",
    "192.168.1.10",
    "db",
    "mysql",
    "localhost.localdomain",
    "my.localhost",
    "fe80::1%lo",
    "",
  ])("%s is remote", (host) => {
    expect(isLocalHost(host)).toBe(false);
  });
});

describe("isLoopbackAddress", () => {
  test.each(["127.0.0.1", "127.5.6.7", "::1", "::ffff:127.0.0.1"])("%s is a loopback peer", (address) => {
    expect(isLoopbackAddress(address)).toBe(true);
  });

  test.each(["10.0.0.1", "::ffff:10.0.0.1", "0.0.0.0", "::", "", "localhost", undefined])(
    "%s is not a loopback peer",
    (address) => {
      expect(isLoopbackAddress(address)).toBe(false);
    },
  );
});

describe("assertLoopbackPeer", () => {
  test("accepts a loopback peer", () => {
    expect(() => assertLoopbackPeer("127.0.0.1")).not.toThrow();
  });

  test.each(["10.0.0.5", undefined])("refuses %s with TLS_REQUIRED, before any credential is sent", (address) => {
    try {
      assertLoopbackPeer(address);
      throw new Error("expected a throw");
    } catch (error) {
      expect(error).toBeInstanceOf(DriverError);
      expect((error as DriverError).code).toBe("TLS_REQUIRED");
    }
  });

  test("checks the address a real socket is connected to", async () => {
    const server = createServer((peer) => peer.end());
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const { port } = server.address() as { port: number };

    const client = netConnect({ host: "127.0.0.1", port });
    await new Promise<void>((resolve, reject) => {
      client.once("connect", resolve);
      client.once("error", reject);
    });

    expect(() => assertLoopbackPeer(client.remoteAddress)).not.toThrow();
    client.destroy();
    await new Promise<void>((resolve) => server.close(() => resolve()));
  });
});

// ─── Lookup limited to the loopback ───

type BaseLookup = Parameters<typeof createLoopbackLookup>[0];

function fakeLookup(addresses: LookupAddress[] | Error): BaseLookup {
  return (_hostname, _options, callback) => {
    if (addresses instanceof Error) callback(addresses, []);
    else callback(null, addresses);
  };
}

function runLookup(base: BaseLookup, options: { all?: boolean } = {}): Promise<unknown> {
  const lookup = createLoopbackLookup(base);
  return new Promise((resolve, reject) => {
    lookup("localhost", options, (error, address, family) => {
      if (error) reject(error);
      else resolve(options.all ? address : { address, family });
    });
  });
}

describe("createLoopbackLookup", () => {
  test("keeps the first loopback address", async () => {
    const base = fakeLookup([
      { address: "::1", family: 6 },
      { address: "127.0.0.1", family: 4 },
    ]);
    await expect(runLookup(base)).resolves.toEqual({ address: "::1", family: 6 });
  });

  test("drops the addresses outside the loopback", async () => {
    const base = fakeLookup([
      { address: "10.0.0.5", family: 4 },
      { address: "127.0.0.1", family: 4 },
    ]);
    await expect(runLookup(base)).resolves.toEqual({ address: "127.0.0.1", family: 4 });
    await expect(runLookup(base, { all: true })).resolves.toEqual([{ address: "127.0.0.1", family: 4 }]);
  });

  test("fails with TLS_REQUIRED when localhost resolves only outside the loopback", async () => {
    const base = fakeLookup([{ address: "10.0.0.5", family: 4 }]);
    await expect(runLookup(base)).rejects.toMatchObject({ code: "TLS_REQUIRED" });
  });

  test("passes a resolver error through", async () => {
    const failure = Object.assign(new Error("getaddrinfo ENOTFOUND"), { code: "ENOTFOUND" });
    await expect(runLookup(fakeLookup(failure))).rejects.toBe(failure);
  });
});
