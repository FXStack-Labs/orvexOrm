// driver/tests/unit/postgres/auth.test.ts
// SCRAM-SHA-256 (RFC 7677 vector, server checks, iteration bounds) and md5.

import { describe, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { md5Response } from "../../../src/postgres/auth/md5";
import { type ScramCache, ScramClient } from "../../../src/postgres/auth/scram-sha-256";
import { DriverError } from "../../../src/protocol/envelope";

const NONCE = "rOprNGfwEbeRWgbNEkqO";
const SERVER_FIRST = "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096";
const CLIENT_FINAL =
  "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=";
const SERVER_FINAL = "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=";

function rfcClient(cache?: ScramCache): ScramClient {
  return new ScramClient(() => "pencil", { user: "user", nonce: NONCE, cache });
}

async function codeOf(promise: Promise<unknown> | (() => unknown)): Promise<string> {
  try {
    await (typeof promise === "function" ? promise() : promise);
  } catch (error) {
    if (error instanceof DriverError) return error.code;
    throw error;
  }
  return "no error";
}

describe("ScramClient (RFC 7677 test vector)", () => {
  test("client-first message", () => {
    expect(rfcClient().clientFirst().toString()).toBe("n,,n=user,r=rOprNGfwEbeRWgbNEkqO");
  });

  test("client-final message with the proof", async () => {
    const client = rfcClient();
    client.clientFirst();
    expect((await client.clientFinal(Buffer.from(SERVER_FIRST))).toString()).toBe(CLIENT_FINAL);
  });

  test("accepts the right server signature", async () => {
    const client = rfcClient();
    client.clientFirst();
    await client.clientFinal(Buffer.from(SERVER_FIRST));
    expect(() => client.verifyServerFinal(Buffer.from(SERVER_FINAL))).not.toThrow();
  });

  test("a forged server signature is AUTH_FAILED", async () => {
    const client = rfcClient();
    client.clientFirst();
    await client.clientFinal(Buffer.from(SERVER_FIRST));
    const forged = "v=AAAATRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=";
    expect(await codeOf(() => client.verifyServerFinal(Buffer.from(forged)))).toBe("AUTH_FAILED");
    expect(await codeOf(() => client.verifyServerFinal(Buffer.from("e=invalid-proof")))).toBe("AUTH_FAILED");
  });

  test("the default nonce is random and the user name empty (PostgreSQL ignores it)", () => {
    const first = new ScramClient(() => "x").clientFirst().toString();
    const second = new ScramClient(() => "x").clientFirst().toString();
    expect(first).toStartWith("n,,n=,r=");
    expect(first).not.toBe(second);
    expect(first.length).toBeGreaterThan("n,,n=,r=".length + 20);
  });
});

describe("ScramClient: SASLprep", () => {
  test("a soft hyphen is removed, as the server does", async () => {
    const withSoftHyphen = `pen${String.fromCharCode(0xad)}cil`;
    const client = new ScramClient(() => withSoftHyphen, { user: "user", nonce: NONCE });
    client.clientFirst();
    expect((await client.clientFinal(Buffer.from(SERVER_FIRST))).toString()).toBe(CLIENT_FINAL);
  });
});

describe("ScramClient: hostile server-first messages", () => {
  const cases: ReadonlyArray<readonly [string, string]> = [
    ["nonce not prefixed by the client nonce", "r=other%abc,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"],
    ["nonce equal to the client nonce", `r=${NONCE},s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096`],
    ["missing salt", `r=${NONCE}x,i=4096`],
    ["iterations below 4096", `r=${NONCE}x,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4095`],
    ["iterations above 1 000 000", `r=${NONCE}x,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=1000001`],
    ["iterations = 2^31", `r=${NONCE}x,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=2147483648`],
    ["iterations not a number", `r=${NONCE}x,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4k`],
    ["mandatory extension", `m=ext,r=${NONCE}x,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096`],
  ];

  test.each(cases)("%s is AUTH_FAILED", async (_name, serverFirst) => {
    const client = rfcClient();
    client.clientFirst();
    expect(await codeOf(client.clientFinal(Buffer.from(serverFirst)))).toBe("AUTH_FAILED");
  });

  test("i = 2^31 fails at once, without hashing", async () => {
    const client = rfcClient();
    client.clientFirst();
    const started = performance.now();
    await codeOf(client.clientFinal(Buffer.from(`r=${NONCE}x,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=2147483648`)));
    expect(performance.now() - started).toBeLessThan(50);
  });

  test("the error message never contains the password", async () => {
    const client = new ScramClient(() => "S3ntinel-Pa55", { nonce: NONCE });
    client.clientFirst();
    try {
      await client.clientFinal(Buffer.from("r=bad,s=,i=1"));
    } catch (error) {
      expect((error as Error).message).not.toContain("S3ntinel");
    }
  });
});

describe("ScramClient: salted password cache", () => {
  test("a second exchange with the same salt and iterations reuses the salted password", async () => {
    const cache: ScramCache = new Map();
    const first = rfcClient(cache);
    first.clientFirst();
    await first.clientFinal(Buffer.from(SERVER_FIRST));
    expect(cache.size).toBe(1);
    const second = rfcClient(cache);
    second.clientFirst();
    expect((await second.clientFinal(Buffer.from(SERVER_FIRST))).toString()).toBe(CLIENT_FINAL);
    expect(cache.size).toBe(1);
  });
});

describe("md5Response", () => {
  test("is md5 of (md5 of password + user, in hex) + salt, prefixed by md5", () => {
    // Reference: md5(md5("secret" + "app") hex + salt 01020304) computed independently.
    const inner = createHash("md5").update("secretapp").digest("hex");
    const salt = Buffer.from([1, 2, 3, 4]);
    const expected = `md5${createHash("md5")
      .update(Buffer.concat([Buffer.from(inner), salt]))
      .digest("hex")}`;
    expect(md5Response("app", "secret", salt)).toBe(expected);
    expect(md5Response("app", "secret", salt)).toHaveLength(35);
  });
});
