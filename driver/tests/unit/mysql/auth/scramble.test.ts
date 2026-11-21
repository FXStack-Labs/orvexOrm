// driver/tests/unit/mysql/auth/scramble.test.ts

import { describe, expect, test } from "bun:test";
import { cachingSha2Scramble } from "../../../../src/mysql/auth/caching-sha2";
import { nativePasswordScramble } from "../../../../src/mysql/auth/native-password";
import { NONCE, nativeMatches, sha2Matches } from "../../../support/mysql-packets";

const PASSWORDS = ["secret", "pässwörd-ünïcode", "x".repeat(200), "with spaces and ;=&"];

describe("nativePasswordScramble", () => {
  test.each(PASSWORDS)("the server check accepts the scramble of %s", (password) => {
    const response = nativePasswordScramble(password, NONCE);
    expect(response.length).toBe(20);
    expect(nativeMatches(response, password, NONCE)).toBe(true);
  });

  test("a wrong password does not match", () => {
    expect(nativeMatches(nativePasswordScramble("wrong", NONCE), "secret", NONCE)).toBe(false);
  });

  test("an empty password sends an empty response", () => {
    expect(nativePasswordScramble("", NONCE).length).toBe(0);
  });

  test("depends on the nonce", () => {
    const other = Buffer.from("jihgfedcba9876543210");
    expect(nativePasswordScramble("secret", NONCE).equals(nativePasswordScramble("secret", other))).toBe(false);
  });
});

describe("cachingSha2Scramble", () => {
  test.each(PASSWORDS)("the server fast-path check accepts the scramble of %s", (password) => {
    const response = cachingSha2Scramble(password, NONCE);
    expect(response.length).toBe(32);
    expect(sha2Matches(response, password, NONCE)).toBe(true);
  });

  test("a wrong password does not match", () => {
    expect(sha2Matches(cachingSha2Scramble("wrong", NONCE), "secret", NONCE)).toBe(false);
  });

  test("an empty password sends an empty response", () => {
    expect(cachingSha2Scramble("", NONCE).length).toBe(0);
  });
});
