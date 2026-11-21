// driver/src/postgres/auth/index.ts
// Authentication exchange after the StartupMessage (plan §3.3): SCRAM-SHA-256 and md5;
// cleartext only when allowed and over verified TLS; Kerberos, GSS, SSPI and SCRAM-PLUS
// refused. After a SCRAM exchange, AuthenticationOk is accepted only once the server has
// proved it knows the password (a server skipping SASLFinal is refused).

import { DriverError } from "../../protocol/envelope";
import { protocolError } from "../../transport/packet-reader";
import type { PgChannel } from "../channel";
import { connectError, parseNotice } from "../errors";
import { passwordMessage, saslInitialResponse, saslResponse } from "../messages";
import { MessageReader } from "../reader";
import { md5Response } from "./md5";
import { SCRAM_SHA_256, type ScramCache, ScramClient } from "./scram-sha-256";

export type AuthContext = {
  readonly user: string;
  readonly password: () => string;
  /** allowCleartextPassword and a verified TLS connection (ADR 0003). */
  readonly cleartextAllowed: boolean;
  readonly scramCache?: ScramCache | undefined;
};

const AUTH = { OK: 0, CLEARTEXT: 3, MD5: 5, SASL: 10, SASL_CONTINUE: 11, SASL_FINAL: 12 } as const;
const MD5_SALT_BYTES = 4;

const CLEARTEXT_REFUSED =
  "the database server asks for the password in clear text; use scram-sha-256 in pg_hba.conf, or set " +
  "allowCleartextPassword=true with sslmode=verify-full (or verify-ca with sslrootcert)";

function unsupported(method: string): DriverError {
  return new DriverError(
    "AUTH_UNSUPPORTED",
    `the database server asks for ${method} authentication, which the driver does not support; ` +
      "use scram-sha-256 (or md5) in pg_hba.conf",
  );
}

type Exchange = { scram: ScramClient | null; verified: boolean; method: string };

function mechanisms(reader: MessageReader): string[] {
  const list: string[] = [];
  for (let name = reader.cstring(); name !== ""; name = reader.cstring()) list.push(name);
  return list;
}

async function step(channel: PgChannel, context: AuthContext, code: number, reader: MessageReader, state: Exchange) {
  switch (code) {
    case AUTH.CLEARTEXT:
      if (!context.cleartextAllowed) throw new DriverError("AUTH_UNSUPPORTED", CLEARTEXT_REFUSED);
      state.method = "password";
      return channel.write(passwordMessage(context.password()));
    case AUTH.MD5:
      state.method = "md5";
      return channel.write(
        passwordMessage(md5Response(context.user, context.password(), reader.bytes(MD5_SALT_BYTES))),
      );
    case AUTH.SASL: {
      if (!mechanisms(reader).includes(SCRAM_SHA_256)) throw unsupported("SASL (without SCRAM-SHA-256)");
      const scram = new ScramClient(context.password, { cache: context.scramCache });
      state.scram = scram;
      state.method = "scram-sha-256";
      return channel.write(saslInitialResponse(SCRAM_SHA_256, scram.clientFirst()));
    }
    case AUTH.SASL_CONTINUE:
      if (state.scram === null) throw protocolError("SASL continuation without a SASL exchange");
      return channel.write(saslResponse(await state.scram.clientFinal(reader.rest())));
    case AUTH.SASL_FINAL:
      if (state.scram === null) throw protocolError("SASL final message without a SASL exchange");
      state.scram.verifyServerFinal(reader.rest());
      state.verified = true;
      return undefined;
    default:
      throw unsupported(`method ${code} (Kerberos, GSS or SSPI)`);
  }
}

/** Runs the exchange until AuthenticationOk; returns the method used. */
export async function authenticate(channel: PgChannel, context: AuthContext): Promise<string> {
  const state: Exchange = { scram: null, verified: false, method: "trust" };
  for (;;) {
    const message = await channel.read();
    if (message.type === "E") throw connectError(parseNotice(message.payload));
    if (message.type !== "R") throw protocolError("unexpected message during authentication");
    const reader = new MessageReader(message.payload);
    const code = reader.i32();
    if (code !== AUTH.OK) {
      await step(channel, context, code, reader, state);
      continue;
    }
    if (state.scram !== null && !state.verified) {
      throw new DriverError(
        "AUTH_FAILED",
        "the database server ended SCRAM authentication without proving its identity",
      );
    }
    return state.method;
  }
}
