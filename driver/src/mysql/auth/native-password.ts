// driver/src/mysql/auth/native-password.ts
// mysql_native_password: SHA1(password) XOR SHA1(nonce + SHA1(SHA1(password))).

import { createHash } from "node:crypto";
import { xorWith } from "./xor";

function sha1(...parts: Buffer[]): Buffer {
  const hash = createHash("sha1");
  for (const part of parts) hash.update(part);
  return hash.digest();
}

export function nativePasswordScramble(password: string, nonce: Buffer): Buffer {
  if (password === "") return Buffer.alloc(0);
  const stage1 = sha1(Buffer.from(password, "utf8"));
  return xorWith(stage1, sha1(nonce, sha1(stage1)));
}
