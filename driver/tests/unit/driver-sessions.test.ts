// driver/tests/unit/driver-sessions.test.ts
// Interactive sessions through the Driver and its exports: owner read at entry, envelopes,
// consumer resource stop, stats, shutdown.

import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import { registerExports } from "../../src/exports";
import { fakeDriverConnector, silentLogger } from "../support/fake-pool-connection";
import { type FiveMShim, installFiveMShim } from "../support/fivem-shim";

let shim: FiveMShim;
let driver: Driver | undefined;

beforeEach(() => {
  shim = installFiveMShim();
});

afterEach(() => {
  driver?.shutdown();
  driver = undefined;
  shim.uninstall();
});

type Exported = (...args: unknown[]) => unknown;
type Envelope = { ok: boolean; value?: Record<string, unknown>; error?: { code: string; message: string } };

function setup(convars: Record<string, string> = {}) {
  const connector = fakeDriverConnector();
  const values: Record<string, string> = {
    orvex_connection_string: "mysql://root@localhost/es",
    orvex_boot_wait_ms: "0",
    ...convars,
  };
  driver = new Driver(
    loadDriverConfig((name) => values[name] ?? ""),
    { connector: connector.open, logger: silentLogger },
  );
  driver.start();
  const registered = new Map<string, Exported>();
  registerExports((name, handler) => registered.set(name, handler), driver);
  const call = async (owner: string, name: string, ...args: unknown[]): Promise<Envelope> => {
    shim.setInvokingResource(owner);
    return (await registered.get(name)?.(...args)) as Envelope;
  };
  return { connector, call, driver };
}

describe("session exports", () => {
  test("begin, sessionQuery, commit: the owner is the invoking resource", async () => {
    const { connector, call } = setup();
    const begun = await call("shop", "begin");
    expect(begun.ok).toBe(true);
    const id = begun.value?.sessionId as string;
    const read = await call("shop", "sessionQuery", id, "SELECT ?", [5], 1);
    expect(read).toMatchObject({ ok: true, value: { rows: [], affectedRows: 0 } });
    expect(await call("bank", "sessionQuery", id, "SELECT 1", [], 0)).toMatchObject({
      ok: false,
      error: { code: "SESSION_FOREIGN" },
    });
    expect(await call("shop", "commit", id)).toEqual({ ok: true, value: {} });
    expect(connector.created[0]?.sent).toEqual(["START TRANSACTION", "SELECT ?", "COMMIT"]);
    expect(await call("shop", "rollback", id)).toEqual({ ok: true, value: { alreadyClosed: true } });
  });

  test("begin hands its options to the transaction start", async () => {
    const { connector, call } = setup();
    const begun = await call("shop", "begin", { isolation: "SERIALIZABLE" });
    expect(begun.ok).toBe(true);
    expect(connector.created[0]?.sent).toEqual(["SET TRANSACTION ISOLATION LEVEL SERIALIZABLE", "START TRANSACTION"]);
  });

  test("an invalid session id is PARAMS_INVALID", async () => {
    const { call } = setup();
    expect(await call("shop", "commit", 42)).toMatchObject({ ok: false, error: { code: "PARAMS_INVALID" } });
  });

  test("stats list the sessions by resource; releaseOwner rolls them back", async () => {
    const { connector, call, driver: subject } = setup();
    await call("shop", "begin");
    await call("bank", "begin");
    expect(subject.stats().sessions).toEqual({ open: 2, pinned: 2, waiting: 0, byResource: { shop: 1, bank: 1 } });
    subject.releaseOwner("shop");
    await Bun.sleep(1);
    expect(subject.stats().sessions).toMatchObject({ open: 1, byResource: { bank: 1 } });
    expect(connector.created[0]?.sent).toEqual(["START TRANSACTION", "ROLLBACK"]);
  });

  test("releaseOwner forgets the time of the stopped resource, not its call count", async () => {
    const { call, driver: subject } = setup();
    await call("shop", "begin");
    await call("bank", "begin");
    expect(Object.keys(subject.stats().resourceLatency).sort()).toEqual(["bank", "shop"]);
    subject.releaseOwner("shop");
    expect(Object.keys(subject.stats().resourceLatency)).toEqual(["bank"]);
    expect(subject.stats().resources).toMatchObject({ shop: 1, bank: 1 });
  });

  test("shutdown destroys the pinned connections synchronously", async () => {
    const { connector, call, driver: subject } = setup();
    await call("shop", "begin");
    subject.shutdown();
    expect(connector.created[0]?.destroyed).toBe(true);
    expect(await call("shop", "begin")).toMatchObject({ ok: false, error: { code: "POOL_CLOSED" } });
  });

  test("a configuration error answers every session export", async () => {
    const { call } = setup({ orvex_connection_string: "" });
    expect(await call("shop", "begin")).toMatchObject({ ok: false, error: { code: "CONFIG_MISSING" } });
  });

  test("the session time limit comes from orvex_transaction_timeout", async () => {
    const { call } = setup({ orvex_transaction_timeout: "1000" });
    const id = (await call("shop", "begin")).value?.sessionId;
    await Bun.sleep(1100);
    expect(await call("shop", "commit", id)).toMatchObject({ ok: false, error: { code: "SESSION_EXPIRED" } });
  });
});
