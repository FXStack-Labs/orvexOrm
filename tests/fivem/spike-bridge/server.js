// tests/fivem/spike-bridge/server.js
// Spike S1 bridge resource (docs/plan-2.0.md, J0). Exports registered synchronously at load,
// as the future driver will do. Console output is the purpose of this resource: it is read
// by the maintainer and pasted into the S1 results.

const net = require("node:net");

const Values = globalThis.OrvexSpikeValues;
const RESOURCE = GetCurrentResourceName();
const STOP_AWAIT_MS = 500;
const SOCKET_TIMEOUT_MS = 2000;
const TAG = `[${RESOURCE}]`;

/** Promises still pending, to see what a resource stop does to them. */
const pending = new Set();

/**
 * @template T
 * @param {Promise<T>} promise
 * @returns {Promise<T>}
 */
function track(promise) {
  pending.add(promise);
  const forget = () => pending.delete(promise);
  promise.then(forget, forget);
  return promise;
}

/** @param {number} ms @returns {Promise<void>} */
function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Resolves `value` after `ms` milliseconds.
 * @param {unknown} ms
 * @param {unknown} value
 */
function delayed(ms, value) {
  const delay = Values.checkDelay(ms);
  return track(sleep(delay).then(() => value));
}

/** @param {unknown} message */
function fail(message) {
  return Promise.reject(new Error(String(message)));
}

/** @param {unknown} message */
function throwSync(message) {
  throw new Error(String(message));
}

function whoami() {
  return { invoking: GetInvokingResource() ?? null, current: GetCurrentResourceName() };
}

/** Calls this resource's own export, as orvexorm would when calling itself. */
function whoamiSelf() {
  return globalThis.exports[RESOURCE].whoami();
}

/**
 * Logs from a socket data callback (TCP loopback), then resolves true.
 * @returns {Promise<boolean>}
 */
function socketLog() {
  return new Promise((resolve, reject) => {
    const server = net.createServer((socket) => socket.end("pong"));
    const timer = setTimeout(() => {
      server.close();
      reject(new Error("socket test timed out"));
    }, SOCKET_TIMEOUT_MS);
    server.listen(0, "127.0.0.1", () => {
      const client = net.connect(server.address().port, "127.0.0.1");
      client.on("data", (data) => {
        console.log(`${TAG} console.log from a socket callback: ${data}`);
        clearTimeout(timer);
        client.end();
        server.close();
        resolve(true);
      });
      client.on("error", reject);
    });
  });
}

// Same path as the driver bundle (driver/src/index.ts): `exports` read from globalThis
// and called unbound, so S1 checks that FiveM puts a callable `exports` there.
const fivemExports = globalThis.exports;

fivemExports("echo", (value) => value);
fivemExports("echoAsync", (value) => Promise.resolve(value));
fivemExports("inspect", (value) => Values.describeJs(value));
fivemExports("make", (kind) => Values.makeValue(kind));
fivemExports("describeKind", (kind) => Values.describeJs(Values.makeValue(kind)));
fivemExports("delayed", delayed);
fivemExports("fail", fail);
fivemExports("throwSync", throwSync);
fivemExports("big", (count) => Values.makeRows(count));
fivemExports("whoami", whoami);
fivemExports("whoamiSelf", whoamiSelf);
fivemExports("socketLog", socketLog);

on("onResourceStop", async (name) => {
  if (name !== RESOURCE) return;
  console.log(`${TAG} onResourceStop: ${pending.size} pending promise(s), awaiting ${STOP_AWAIT_MS} ms`);
  await sleep(STOP_AWAIT_MS);
  console.log(`${TAG} onResourceStop: await finished (if you read this line, the handler ran to the end)`);
});

console.log(`${TAG} loaded, Node ${process.versions.node}, ${Values.KINDS.length} JS kinds`);
