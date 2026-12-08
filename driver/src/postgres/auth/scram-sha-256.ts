// driver/src/postgres/auth/scram-sha-256.ts
// SCRAM-SHA-256 client (RFC 5802 / 7677) without channel binding (plan §3.3, no -PLUS).
// The server nonce must extend the client nonce, the iteration count stays in
// [4096, 1 000 000] (a hostile count is refused before any hashing), pbkdf2 runs
// asynchronously (the event loop is shared with FXServer), the server signature is
// compared in constant time. The salted password is cached per salt and count.

import { createHash, createHmac, pbkdf2, randomBytes, timingSafeEqual } from "node:crypto";
import { DriverError } from "../../protocol/envelope";
import { OneAtATime } from "./one-at-a-time";
import { inTable, L_CAT, PROHIBITED_OUTPUT, RAND_AL_CAT, UNASSIGNED } from "./saslprep-tables";

export const SCRAM_SHA_256 = "SCRAM-SHA-256";
export const MIN_ITERATIONS = 4096;
export const MAX_ITERATIONS = 1_000_000;

/** Salted passwords keyed by "salt:iterations"; one cache per configured password. */
export type ScramCache = Map<string, Buffer>;

export type ScramOptions = {
  /** User name in the SCRAM message; PostgreSQL ignores it and libpq sends none. */
  readonly user?: string;
  /** Client nonce (tests); 18 random bytes in base64 by default. */
  readonly nonce?: string;
  readonly cache?: ScramCache | undefined;
};

const NONCE_BYTES = 18;
const KEY_BYTES = 32;
const MAX_CACHED = 16;
const GS2_HEADER = "n,,";
/** base64("n,,"): channel binding data of a client that does not bind. */
const CHANNEL_BINDING = "biws";
const BASE64 = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;
const PRINTABLE_NONCE = /^[\x21-\x2b\x2d-\x7e]+$/;
const ITERATIONS = /^[1-9][0-9]{0,9}$/;
const SPACE = 0x20;
/** RFC 3454 table C.1.2: non-ASCII spaces, mapped to SPACE (checked before B.1, as PostgreSQL does). */
const NON_ASCII_SPACES: ReadonlySet<number> = new Set([
  0x00a0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200a, 0x200b,
  0x202f, 0x205f, 0x3000,
]);
/** RFC 3454 table B.1: code points SASLprep removes (soft hyphen, joiners, variation selectors). */
const MAPPED_TO_NOTHING: ReadonlySet<number> = new Set([
  0x00ad, 0x034f, 0x1806, 0x180b, 0x180c, 0x180d, 0x200b, 0x200c, 0x200d, 0x2060, 0xfe00, 0xfe01, 0xfe02, 0xfe03,
  0xfe04, 0xfe05, 0xfe06, 0xfe07, 0xfe08, 0xfe09, 0xfe0a, 0xfe0b, 0xfe0c, 0xfe0d, 0xfe0e, 0xfe0f, 0xfeff,
]);

function authFailed(detail: string): DriverError {
  return new DriverError("AUTH_FAILED", `SCRAM-SHA-256 authentication failed: ${detail}`);
}

/** RFC 3454 §6: with a right-to-left character, no left-to-right one, and right-to-left at both ends. */
function breaksBidiRule(codes: readonly number[]): boolean {
  if (!codes.some((code) => inTable(RAND_AL_CAT, code))) return false;
  const ends = [codes[0] as number, codes[codes.length - 1] as number];
  return codes.some((code) => inTable(L_CAT, code)) || !ends.every((code) => inTable(RAND_AL_CAT, code));
}

/**
 * SASLprep (RFC 4013) as PostgreSQL's pg_saslprep applies it, which the server also applies when
 * it stores the password: map, then check the mapped code points (PostgreSQL checks them before
 * NFKC), then normalize. When pg_saslprep refuses the text (empty once mapped, prohibited or
 * unassigned in Unicode 3.2, bidi rule), PostgreSQL keeps the raw password: so does the client.
 */
function saslPrep(password: string): string {
  const mapped = [...password]
    .map((char) => char.codePointAt(0) as number)
    .map((code) => (NON_ASCII_SPACES.has(code) ? SPACE : code))
    .filter((code) => !MAPPED_TO_NOTHING.has(code));
  if (mapped.length === 0) return password;
  if (mapped.some((code) => inTable(PROHIBITED_OUTPUT, code) || inTable(UNASSIGNED, code))) return password;
  if (breaksBidiRule(mapped)) return password;
  return mapped
    .map((code) => String.fromCodePoint(code))
    .join("")
    .normalize("NFKC");
}

function hmac(key: Buffer, data: string | Buffer): Buffer {
  return createHmac("sha256", key).update(data).digest();
}

function xor(left: Buffer, right: Buffer): Buffer {
  return Buffer.from(left.map((byte, index) => byte ^ (right[index] as number)));
}

/** One derivation at a time for the whole driver: at most one threadpool thread hashing. */
const DERIVATIONS = new OneAtATime();

function saltPassword(password: string, salt: Buffer, iterations: number): Promise<Buffer> {
  return DERIVATIONS.run(
    () =>
      new Promise((resolve, reject) => {
        pbkdf2(password, salt, iterations, KEY_BYTES, "sha256", (error, key) => (error ? reject(error) : resolve(key)));
      }),
  );
}

type ServerFirst = {
  readonly nonce: string;
  readonly salt: Buffer;
  readonly saltText: string;
  readonly iterations: number;
};

function attributes(message: string): Map<string, string> {
  const map = new Map<string, string>();
  for (const part of message.split(",")) {
    const separator = part.indexOf("=");
    if (separator !== 1) throw authFailed("malformed server message");
    map.set(part.slice(0, 1), part.slice(2));
  }
  return map;
}

function parseServerFirst(text: string, clientNonce: string): ServerFirst {
  const fields = attributes(text);
  if (fields.has("m")) throw authFailed("the server asked for an unsupported extension");
  const nonce = fields.get("r") ?? "";
  const saltText = fields.get("s") ?? "";
  const count = fields.get("i") ?? "";
  if (!nonce.startsWith(clientNonce) || nonce.length <= clientNonce.length || !PRINTABLE_NONCE.test(nonce)) {
    throw authFailed("the server nonce does not extend the client nonce");
  }
  if (saltText === "" || !BASE64.test(saltText)) throw authFailed("missing or invalid salt");
  const iterations = ITERATIONS.test(count) ? Number(count) : Number.NaN;
  if (!(iterations >= MIN_ITERATIONS && iterations <= MAX_ITERATIONS)) {
    throw authFailed(`iteration count outside ${MIN_ITERATIONS}..${MAX_ITERATIONS}`);
  }
  return { nonce, salt: Buffer.from(saltText, "base64"), saltText, iterations };
}

export class ScramClient {
  private readonly clientNonce: string;
  private readonly user: string;
  private readonly cache: ScramCache | undefined;
  private clientFirstBare = "";
  private expectedSignature: Buffer | null = null;

  constructor(
    private readonly password: () => string,
    options: ScramOptions = {},
  ) {
    this.clientNonce = options.nonce ?? randomBytes(NONCE_BYTES).toString("base64");
    this.user = options.user ?? "";
    this.cache = options.cache;
  }

  clientFirst(): Buffer {
    this.clientFirstBare = `n=${this.user},r=${this.clientNonce}`;
    return Buffer.from(GS2_HEADER + this.clientFirstBare, "utf8");
  }

  async clientFinal(serverFirstMessage: Buffer): Promise<Buffer> {
    const serverFirst = serverFirstMessage.toString("utf8");
    const parsed = parseServerFirst(serverFirst, this.clientNonce);
    const salted = await this.saltedPassword(parsed);
    const clientKey = hmac(salted, "Client Key");
    const storedKey = createHash("sha256").update(clientKey).digest();
    const withoutProof = `c=${CHANNEL_BINDING},r=${parsed.nonce}`;
    const authMessage = `${this.clientFirstBare},${serverFirst},${withoutProof}`;
    const proof = xor(clientKey, hmac(storedKey, authMessage));
    this.expectedSignature = hmac(hmac(salted, "Server Key"), authMessage);
    return Buffer.from(`${withoutProof},p=${proof.toString("base64")}`, "utf8");
  }

  /** Throws AUTH_FAILED unless the server proved it knows the password too. */
  verifyServerFinal(serverFinalMessage: Buffer): void {
    const expected = this.expectedSignature;
    if (expected === null) throw authFailed("server final message before the client proof");
    const fields = attributes(serverFinalMessage.toString("utf8"));
    if (fields.has("e")) throw authFailed("the server refused the proof");
    const verifier = fields.get("v") ?? "";
    const signature = BASE64.test(verifier) ? Buffer.from(verifier, "base64") : Buffer.alloc(0);
    if (signature.length !== expected.length || !timingSafeEqual(signature, expected)) {
      throw authFailed("the server signature is wrong (the server does not know the password)");
    }
  }

  private async saltedPassword(server: ServerFirst): Promise<Buffer> {
    const key = `${server.saltText}:${server.iterations}`;
    const cached = this.cache?.get(key);
    if (cached !== undefined) return cached;
    let salted: Buffer;
    try {
      salted = await saltPassword(saslPrep(this.password()), server.salt, server.iterations);
    } catch {
      throw new DriverError("INTERNAL_ERROR", "unexpected error while hashing the password");
    }
    if (this.cache !== undefined) {
      if (this.cache.size >= MAX_CACHED) this.cache.clear();
      this.cache.set(key, salted);
    }
    return salted;
  }
}
