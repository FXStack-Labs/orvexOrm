// driver/tests/unit/postgres/channel-coalesced.test.ts
// The last answer of a command and an unsolicited message in one TCP chunk (ARGUS A-02):
// the message is queued while the command is still busy, so ending the command must treat
// it as an idle message (CONNECTION_LOST for an ErrorResponse) and close the socket.

import { describe, expect, test } from "bun:test";
import { PgChannel } from "../../../src/postgres/channel";
import { PgFramer } from "../../../src/postgres/framing";
import { DriverError } from "../../../src/protocol/envelope";
import { pg } from "../../support/fake-pg-server";
import { FakeSocket } from "../../support/fake-socket";

function openChannel(): { channel: PgChannel; socket: FakeSocket } {
  const channel = new PgChannel(new PgFramer(), { onParameter: () => undefined, onNotice: () => undefined });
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

describe("PgChannel, last answer and unsolicited message in one chunk", () => {
  test("ReadyForQuery + FATAL: the command ends, then the channel fails with CONNECTION_LOST", async () => {
    const { channel, socket } = openChannel();
    channel.beginCommand();
    const reading = channel.read();
    socket.receive(Buffer.concat([pg.ready("I"), pg.error("57P01", "terminating connection", "FATAL")]));
    expect((await reading).type).toBe("Z");
    channel.endCommand();
    expect(channel.isOpen).toBe(false);
    expect(socket.destroyed).toBe(true);
    const error = await failure(channel.read());
    expect(error.code).toBe("CONNECTION_LOST");
    expect(() => channel.beginCommand()).toThrow(DriverError);
  });

  test("ReadyForQuery + anything else: PROTOCOL_ERROR and the socket is closed", async () => {
    const { channel, socket } = openChannel();
    channel.beginCommand();
    const reading = channel.read();
    socket.receive(Buffer.concat([pg.ready("I"), pg.complete("SELECT 1")]));
    await reading;
    channel.endCommand();
    expect(channel.isOpen).toBe(false);
    expect(socket.destroyed).toBe(true);
    expect((await failure(channel.read())).code).toBe("PROTOCOL_ERROR");
  });

  test("asynchronous messages after ReadyForQuery are still absorbed", async () => {
    const { channel, socket } = openChannel();
    channel.beginCommand();
    const reading = channel.read();
    socket.receive(Buffer.concat([pg.ready("I"), pg.notice("NOTICE"), pg.parameter("TimeZone", "UTC")]));
    await reading;
    channel.endCommand();
    expect(channel.isOpen).toBe(true);
    expect(socket.destroyed).toBe(false);
  });
});
