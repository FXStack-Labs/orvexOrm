// driver/tests/unit/mysql/channel-coalesced.test.ts
// The last packet of a command and an unsolicited packet in one TCP chunk (ARGUS A-02):
// the unsolicited packet restarts the sequence at 0, so it is out of sequence while the
// command is still running. The command must still get its last packet (an applied write
// stays reported as applied) and the unsolicited packet is then handled as an idle one.

import { describe, expect, test } from "bun:test";
import { PacketChannel } from "../../../src/mysql/channel";
import { MysqlFramer } from "../../../src/mysql/framing";
import { DriverError } from "../../../src/protocol/envelope";
import { FakeSocket } from "../../support/fake-socket";
import { errPacket, okPacket } from "../../support/mysql-packets";

function frame(seq: number, payload: Buffer): Buffer {
  const header = Buffer.alloc(4);
  header.writeUIntLE(payload.length, 0, 3);
  header[3] = seq;
  return Buffer.concat([header, payload]);
}

function openChannel(): { channel: PacketChannel; socket: FakeSocket } {
  const channel = new PacketChannel(new MysqlFramer());
  const socket = new FakeSocket();
  channel.attach(socket.asSocket());
  return { channel, socket };
}

async function failure(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a DriverError");
}

describe("PacketChannel, last packet and unsolicited packet in one chunk", () => {
  test("OK (seq 1) + idle ERR (seq 0): the OK is returned, then the channel fails with CONNECTION_LOST", async () => {
    const { channel, socket } = openChannel();
    channel.beginCommand();
    await channel.write(Buffer.from([0x03]));
    const reading = channel.read();
    socket.receive(Buffer.concat([frame(1, okPacket()), frame(0, errPacket(4031, "HY000", "idle timeout"))]));
    expect(await reading).toEqual(okPacket());
    channel.endCommand();
    expect(channel.isOpen).toBe(false);
    expect(socket.destroyed).toBe(true);
    const error = await failure(channel.read());
    expect(error.code).toBe("CONNECTION_LOST");
    expect(error.details.dbCode).toBe(4031);
  });

  test("a packet out of sequence that the command reads is still PROTOCOL_ERROR", async () => {
    const { channel, socket } = openChannel();
    channel.beginCommand();
    await channel.write(Buffer.from([0x03]));
    const first = channel.read();
    socket.receive(Buffer.concat([frame(1, Buffer.from([0x01])), frame(5, okPacket())]));
    expect(await first).toEqual(Buffer.from([0x01]));
    const error = await failure(channel.read());
    expect(error.code).toBe("PROTOCOL_ERROR");
    expect(channel.isOpen).toBe(false);
    expect(socket.destroyed).toBe(true);
  });

  test("a packet out of sequence arriving while a read waits is PROTOCOL_ERROR", async () => {
    const { channel, socket } = openChannel();
    channel.beginCommand();
    await channel.write(Buffer.from([0x03]));
    const reading = channel.read();
    socket.receive(frame(7, okPacket()));
    expect((await failure(reading)).code).toBe("PROTOCOL_ERROR");
    expect(socket.destroyed).toBe(true);
  });

  test("a packet left unread when the command ends closes the connection", async () => {
    const { channel, socket } = openChannel();
    channel.beginCommand();
    await channel.write(Buffer.from([0x03]));
    const reading = channel.read();
    socket.receive(Buffer.concat([frame(1, okPacket()), frame(2, okPacket())]));
    await reading;
    channel.endCommand();
    expect(channel.isOpen).toBe(false);
    expect(socket.destroyed).toBe(true);
    expect((await failure(channel.read())).code).toBe("PROTOCOL_ERROR");
  });
});
