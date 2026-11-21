// driver/tests/unit/mysql/auth/rsa.test.ts

import { describe, expect, test } from "bun:test";
import { constants, generateKeyPairSync, privateDecrypt } from "node:crypto";
import { encryptPasswordRsa } from "../../../../src/mysql/auth/rsa";
import { NONCE } from "../../../support/mysql-packets";

const { publicKey, privateKey } = generateKeyPairSync("rsa", {
  modulusLength: 2048,
  publicKeyEncoding: { type: "spki", format: "pem" },
  privateKeyEncoding: { type: "pkcs8", format: "pem" },
});

function serverDecrypt(encrypted: Buffer): string {
  const xored = privateDecrypt(
    { key: privateKey, padding: constants.RSA_PKCS1_OAEP_PADDING, oaepHash: "sha1" },
    encrypted,
  );
  const plain = Buffer.from(xored.map((byte, index) => byte ^ (NONCE[index % NONCE.length] ?? 0)));
  expect(plain[plain.length - 1]).toBe(0);
  return plain.subarray(0, -1).toString("utf8");
}

describe("encryptPasswordRsa", () => {
  test.each(["secret", "a-password-longer-than-the-twenty-byte-nonce", "ünïcode", ""])(
    "the server decrypts %s with OAEP and the nonce",
    (password) => {
      const encrypted = encryptPasswordRsa(password, NONCE, Buffer.from(publicKey));
      expect(encrypted.length).toBe(256);
      expect(serverDecrypt(encrypted)).toBe(password);
    },
  );

  test("an invalid public key is a protocol error", () => {
    expect(() => encryptPasswordRsa("secret", NONCE, Buffer.from("not a key"))).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });
});
