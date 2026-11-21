// driver/src/mysql/auth/rsa.ts
// caching_sha2_password full authentication without TLS: the password (with its NUL) is
// XORed with the nonce, then encrypted with the server RSA public key (OAEP, SHA-1).
// Only used on a local TCP connection (ADR 0003): an attacker in the middle could swap the key.

import { constants, publicEncrypt } from "node:crypto";
import { protocolError } from "../../transport/packet-reader";
import { xorWith } from "./xor";

export function encryptPasswordRsa(password: string, nonce: Buffer, publicKeyPem: Buffer): Buffer {
  const plain = xorWith(Buffer.from(`${password}\0`, "utf8"), nonce);
  try {
    return publicEncrypt({ key: publicKeyPem, padding: constants.RSA_PKCS1_OAEP_PADDING, oaepHash: "sha1" }, plain);
  } catch {
    throw protocolError("the server sent an unusable RSA public key");
  }
}
