// driver/tests/smoke/bundle-smoke.ts
// Smoke test of the committed bundle (dist/orvex-driver.js) under Node 22, the FXServer
// runtime, on Linux and Windows (plan 2.0 §6.4, J12). No database: the bundle loads with
// FiveM globals stood in, registers every export, answers envelopes for a closed port, a bad
// param and a missing CA file, then the stop of orvexorm leaves no handle open, so Node
// exits on its own. Bun bundles this file (bundle-smoke.sh); Node only runs it:
//   node bundle-smoke.cjs <path of orvex-driver.js>

import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { EXPORT_NAMES } from "../../src/exports";
import { installFiveMShim } from "../support/fivem-shim";

type Envelope = { ok: boolean; value?: unknown; error?: { code: string; message: string } };
type Exported = (...args: unknown[]) => Envelope | Promise<Envelope>;

/** A port nothing listens on: the connection is refused at once. */
const CLOSED_PORT = 1;
const EXIT_DEADLINE_MS = 10_000;
const PASSWORD = "s3ntinel-smoke-pa55";

const bundlePath = process.argv[2];
if (bundlePath === undefined) throw new Error("usage: node bundle-smoke.cjs <path of orvex-driver.js>");

const failures: string[] = [];
const logged: string[] = [];

function check(name: string, condition: boolean, detail: string): void {
  process.stdout.write(`${condition ? "ok  " : "FAIL"} ${name}${condition ? "" : `: ${detail}`}\n`);
  if (!condition) failures.push(name);
}

function captureConsole(): void {
  const keep = (...args: unknown[]) => logged.push(args.map(String).join(" "));
  console.warn = keep;
  console.error = keep;
}

/** Loads a fresh copy of the bundle with `url` as orvex_connection_string. */
function loadBundle(url: string) {
  const shim = installFiveMShim();
  const resourceDir = mkdtempSync(join(tmpdir(), "orvexorm-smoke-"));
  (globalThis as unknown as { GetResourcePath: () => string }).GetResourcePath = () => resourceDir;
  shim.setConvar("orvex_connection_string", url);
  shim.setConvar("orvex_boot_wait_ms", "0");
  const path = resolve(bundlePath as string);
  delete require.cache[path];
  require(path);
  const call = async (name: string, ...args: unknown[]): Promise<Envelope> => {
    const handler = shim.registered.get(name) as Exported | undefined;
    if (handler === undefined) throw new Error(`export ${name} is not registered`);
    return handler(...args);
  };
  return { shim, call };
}

async function codeOf(envelope: Promise<Envelope>): Promise<string> {
  const answer = await envelope;
  return answer.ok ? "ok" : (answer.error?.code ?? "no code");
}

async function main(): Promise<void> {
  captureConsole();
  process.stdout.write(`Node ${process.versions.node} on ${process.platform}\n`);

  const mysql = loadBundle(`mysql://orvex:${PASSWORD}@127.0.0.1:${CLOSED_PORT}/game?connectTimeout=2000`);
  const missing = EXPORT_NAMES.filter((name) => !mysql.shim.registered.has(name));
  check("every export is registered", missing.length === 0, `missing ${missing.join(", ")}`);
  const info = await mysql.call("info");
  const value = info.value as { dialect?: string; version?: string } | undefined;
  check("info answers the dialect", info.ok && value?.dialect === "mysql", JSON.stringify(info));
  check("info answers the version", typeof value?.version === "string", JSON.stringify(info));
  const ping = await codeOf(mysql.call("ping"));
  check("a closed port answers CONNECT_FAILED", ping === "CONNECT_FAILED", ping);
  const params = await codeOf(mysql.call("query", "SELECT ?", [{ nested: true }], 1));
  check("a table param answers PARAMS_INVALID", params === "PARAMS_INVALID", params);
  const named = await codeOf(mysql.call("query", 42, [], 0));
  check("a non-string SQL answers PARAMS_INVALID", named === "PARAMS_INVALID", named);
  mysql.shim.emit("onResourceStop", "orvexorm");
  const closed = await codeOf(mysql.call("ping"));
  check("after the stop, calls answer POOL_CLOSED", closed === "POOL_CLOSED", closed);
  mysql.shim.uninstall();

  const pg = loadBundle(
    `postgres://orvex:${PASSWORD}@192.0.2.10:5432/game?sslmode=verify-full&sslrootcert=certs/missing.pem&connectTimeout=2000`,
  );
  const pgInfo = await pg.call("info");
  check(
    "PostgreSQL info answers its dialect",
    (pgInfo.value as { dialect?: string })?.dialect === "postgres",
    JSON.stringify(pgInfo),
  );
  const pgPing = await pg.call("ping");
  const pgCode = pgPing.ok ? "ok" : (pgPing.error?.code ?? "");
  check("a missing CA file answers CONFIG_INVALID", pgCode === "CONFIG_INVALID", JSON.stringify(pgPing));
  check(
    "the CA error names sslrootcert",
    (pgPing.error?.message ?? "").includes("sslrootcert"),
    JSON.stringify(pgPing),
  );
  pg.shim.emit("onResourceStop", "orvexorm");
  pg.shim.uninstall();

  check("no log line holds the password", !logged.join("\n").includes(PASSWORD), logged.join(" | "));
  if (failures.length > 0) {
    process.stdout.write(`${failures.length} check(s) failed\n`);
    process.exit(1);
  }
  // Every socket and timer must be gone after the stops: Node then exits before this fires.
  setTimeout(() => {
    process.stdout.write(`FAIL the process still has open handles ${EXIT_DEADLINE_MS} ms after the stop\n`);
    process.exit(1);
  }, EXIT_DEADLINE_MS).unref();
}

main().catch((error: unknown) => {
  process.stdout.write(`FAIL ${String(error)}\n`);
  process.exit(1);
});
