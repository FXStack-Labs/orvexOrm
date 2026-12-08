// driver/tests/unit/postgres/auth.test.ts
// SCRAM-SHA-256 (RFC 7677 vector, server checks, iteration bounds) and md5.

import { describe, expect, test } from "bun:test";
import { createHash, createHmac } from "node:crypto";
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

  // Verifiers read from pg_authid (PostgreSQL 17, CREATE ROLE ... PASSWORD), unless noted. When
  // pg_saslprep refuses the prepared text (unassigned in Unicode 3.2, private use, bidi rule...),
  // the server keeps the raw password: the client must derive the same key.
  test.each([
    [
      "no-break space and an emoji (unassigned in Unicode 3.2): raw",
      "a\u00a0b\u{1f600}",
      "SCRAM-SHA-256$4096:V12jemmJWFieZJVz7pbYCg==$hiDGXJGs2NaK4wjL57Bw8Me8YBIgu8GJZ78/2CDLcTY=:CLHfg9KPWwXvD78487/pb9gTh5brjGco42nT/nsaJ2I=",
    ],
    [
      "ligature and an emoji: raw",
      "\ufb01\u{1f600}",
      "SCRAM-SHA-256$4096:IIUsMVnUzETpgHVhEOy6wA==$IZRGiX3hHTPvHzV4XldfN39wiLjf2xb3+Aeibm4Nf10=:Oh8BN+yI9elS1sAx/pZiXCWdeLMyeq7Hq+LewGrcsfU=",
    ],
    [
      "decomposed accent and ₽ (unassigned in Unicode 3.2): raw",
      "cafe\u0301\u20bd",
      "SCRAM-SHA-256$4096:fOPFA4Wz1i432AFXn8YlFg==$Vzhn9fLqGmrK6l+h6Qo93+uOUdtqS364A1oiRyoVQWI=:Y5yTwJy3oPhqVEIlJExqdeKqCubC2mHuoj8y/Kx15XA=",
    ],
    [
      "ligature and a private use character: raw",
      "\ufb01\ue000",
      "SCRAM-SHA-256$4096:6bwyU3bPGTXxnkCCWpkcfQ==$qNavQalrR01UarvHa3BohJg3I/rNIgHLBGWKrjIRY+c=:qpIEPWCpjClaeU0xY/PhUs8+h7tgkbasrsuiytoVHYs=",
    ],
    [
      "ligature and Hebrew (left-to-right with right-to-left): raw",
      "\ufb01\u05d0",
      "SCRAM-SHA-256$4096:jOYcVv5wYMgiZVekdY+3UA==$Qq9lfs+TV8m7tnvA9i/Ju3oa/8QLAgL2tBx6kgZWfqc=:NcgtIcVVPfFkhcn6Mvl1cRGQuNqE9IyHOzv6FeVc4gE=",
    ],
    [
      "Hebrew not first (bidi rule): raw",
      "1\u00a0\u05d0",
      "SCRAM-SHA-256$4096:UYZUDH2dVP1SF6i5IhVoBQ==$PsayU/ToyIC5OxV4BTQfNNGeMXx5aJNciPWGINO67sE=:MEmul9zdhWEdTRfC/Z4LrmKqVP/oz4HYB2ga/FpzyFc=",
    ],
    [
      "ligature and a left-to-right mark: raw",
      "\ufb01\u200e",
      "SCRAM-SHA-256$4096:gIZiPmxovbkk3S5vdh9ixQ==$IEE0SQYTWtd7UllOB7ExiEoKcqzm5tOWDQMWiziZZYs=:1voinMJ7qvTaExBt/5w7UTdgw6tlBpZvZIMGWaemYN4=",
    ],
    [
      "ligature and a tagging character: raw",
      "\ufb01\u{e0001}",
      "SCRAM-SHA-256$4096:cRFJOdO84Q/HBAWQquymEA==$7WP5Fgp2DuuQ9hKScm6AnnlmXUpdr2dOwuPv5ArhRSw=:ejpUQdZlyxGhBQD8axmt+tUnXrBnRB5Dfqz1T6x4EBE=",
    ],
    [
      "only a soft hyphen (empty once mapped): raw",
      "\u00ad",
      "SCRAM-SHA-256$4096:dV1SlXmKV/uGxE/H2xObnA==$v2xViTDPo7d9jziG6WtPp8Q0JKEQ76O/eKkwaSGoZB4=:QJEbL0m9Hvt29wfY2dDL84wEH0NiebX0r2NHZBt2fHM=",
    ],
    [
      "ASCII space and an emoji: unchanged",
      "a b\u{1f600}",
      "SCRAM-SHA-256$4096:0EFmuSij9HBn1k/TWWf1QA==$26Fk3KS7BMN+uIvnT0/wwfaUc8HK9MyLYOrNhNQpH2Q=:ahGfq4BoF7jIdt4pFhwXSrKN1keocIoBs4dMSY7TAms=",
    ],
    [
      "é in NFC and ₽: unchanged",
      "caf\u00e9\u20bd",
      "SCRAM-SHA-256$4096:UjmT+O2Z0twRc1UoSkF5Wg==$3LXIJ0E0s4a1CgRJcojab6OcyeeKpj4ZtatOp54EfhM=:CfpXYNP2t8x4aig1RV0j6xQFPIP0KriAU/J0V4Z0eHA=",
    ],
    [
      "Hebrew around a no-break space: prepared",
      "\u05d0\u00a0\u05d1",
      "SCRAM-SHA-256$4096:2JxH9u1i5wDShfgf41g4EQ==$v2gJI6qv5MRsT1qL4w6eKGz6/ABBkytPHouJATJL6kw=:VjBw9KFyYcAWnS1al6pxsIF2jaD6ua2FsowwEyYjW40=",
    ],
    [
      "ligature alone: prepared",
      "\ufb01",
      "SCRAM-SHA-256$4096:qD4+JlQLVJm2iKUv8q8XSw==$9rCY0mmPg005kyw9E2Ub5b2r5CxXzlqVD6vESeaM/48=:1YRWBGgMwdm6Tgf3R+z5gbmY6B0NFsGyCz15VXSEbXk=",
    ],
    // From libpq 16 (PQencryptPasswordConn, the same src/common/saslprep.c as the server). NFKC
    // of U+FB1D ends with U+05B4, not RandALCat: prepared only if the bidi rule is checked on the
    // mapped code points, before NFKC, as pg_saslprep does.
    [
      "Hebrew ending with yod-hiriq (bidi rule before NFKC): prepared",
      "\u05d0\u05d9\ufb1d",
      "SCRAM-SHA-256$4096:MOywFgNWg4o8+U7VeU0xDw==$d36Qu8KSCCKiMQBfX6NLq+PI1x29yCpi5sAyVUNLMG8=:9DaH1adw/nmC19VtK9zOJoUhmA6IIQjZBq1MxRf5I6E=",
    ],
  ])("PostgreSQL verifier: %s", async (_name, password, verifier) => {
    const [, parameters = "", keys = ""] = verifier.split("$");
    const [iterations = "", salt = ""] = parameters.split(":");
    const serverKey = Buffer.from(keys.split(":")[1] ?? "", "base64");
    const client = new ScramClient(() => password, { nonce: NONCE });
    const clientFirstBare = client.clientFirst().toString().slice("n,,".length);
    const serverFirst = `r=${NONCE}srv,s=${salt},i=${iterations}`;
    const clientFinal = (await client.clientFinal(Buffer.from(serverFirst))).toString();
    const withoutProof = clientFinal.slice(0, clientFinal.indexOf(",p="));
    const authMessage = `${clientFirstBare},${serverFirst},${withoutProof}`;
    const signature = createHmac("sha256", serverKey).update(authMessage).digest("base64");
    expect(await codeOf(() => client.verifyServerFinal(Buffer.from(`v=${signature}`)))).toBe("no error");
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
