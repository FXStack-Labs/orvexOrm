// driver/src/mysql/auth/xor.ts

/** XOR of `data` with `key` repeated over its length; an empty key is a bug, never a no-op. */
export function xorWith(data: Buffer, key: Buffer): Buffer {
  if (key.length === 0) throw new RangeError("xorWith needs a non-empty key");
  const out = Buffer.alloc(data.length);
  for (let index = 0; index < data.length; index += 1) {
    out[index] = (data[index] ?? 0) ^ (key[index % key.length] ?? 0);
  }
  return out;
}
