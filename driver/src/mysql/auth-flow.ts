// driver/src/mysql/auth-flow.ts
// Authentication phase after HandshakeResponse41: OK, ERR, AuthSwitchRequest (once),
// AuthMoreData. Anything else (LOCAL INFILE request included) is a protocol error.

import { PacketReader, protocolError } from "../transport/packet-reader";
import { type AuthContext, type AuthExchange, startAuth, unsupportedPlugin } from "./auth";
import type { PacketChannel } from "./channel";
import { PACKET } from "./constants";
import { connectError, parseErrPacket } from "./err-packet";

const OLD_PASSWORD_PLUGIN = "mysql_old_password";

function stripTrailingNul(bytes: Buffer): Buffer {
  return bytes.length > 0 && bytes[bytes.length - 1] === 0 ? bytes.subarray(0, -1) : bytes;
}

/** AuthSwitchRequest: 0xfe, plugin name, new nonce. A lone 0xfe is the pre-4.1 method. */
function switchedExchange(packet: Buffer, context: AuthContext): AuthExchange {
  if (packet.length === 1) throw unsupportedPlugin(OLD_PASSWORD_PLUGIN, context.flavor);
  const reader = new PacketReader(packet);
  reader.u8();
  const plugin = reader.nulString();
  return startAuth(plugin, context, stripTrailingNul(reader.rest()));
}

/** Runs the exchange to the final OK; returns how the user was authenticated. */
export async function authenticate(channel: PacketChannel, first: AuthExchange, context: AuthContext): Promise<string> {
  let exchange = first;
  let switched = false;
  for (;;) {
    const packet = await channel.read();
    const kind = packet[0];
    if (kind === PACKET.OK) return exchange.method();
    if (kind === PACKET.ERR) throw connectError(parseErrPacket(packet));
    if (kind === PACKET.AUTH_SWITCH) {
      if (switched) throw protocolError("second authentication switch request");
      switched = true;
      exchange = switchedExchange(packet, context);
      await channel.write(exchange.initialResponse);
    } else if (kind === PACKET.AUTH_MORE_DATA) {
      const reply = exchange.onMoreData(packet.subarray(1));
      if (reply !== null) await channel.write(reply);
    } else {
      throw protocolError("unexpected packet during authentication");
    }
  }
}
