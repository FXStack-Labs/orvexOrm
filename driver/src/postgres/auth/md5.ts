// driver/src/postgres/auth/md5.ts
// AuthenticationMD5Password answer: "md5" + md5(md5(password + user) in hex + salt).

import { createHash } from "node:crypto";

function md5Hex(data: Buffer | string): string {
  return createHash("md5").update(data).digest("hex");
}

export function md5Response(user: string, password: string, salt: Buffer): string {
  const inner = md5Hex(Buffer.from(password + user, "utf8"));
  return `md5${md5Hex(Buffer.concat([Buffer.from(inner, "latin1"), salt]))}`;
}
