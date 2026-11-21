// tests/fivem/j4-consumer/lag.js
// J4 criterion (plan §3.7): event-loop lag of the shared Node runtime while the driver works.
// monitorEventLoopDelay records nothing under FXServer (its libuv loop is pumped by the server
// tick), so a timer chain measures it: each 1 ms timer reports how late it fired. Timers only
// run when the server pumps the loop: compare a measure under load with one at rest.
// `orvexlag start` starts the sampling, `orvexlag stop` prints p50, p99 and max in ms.
// Printing is the purpose of this test resource.

const CONSOLE_SOURCE = 0;
const PERIOD_MS = 1;
/** Samples later than this are listed with their time since the start. */
const STALL_MS = 100;

let samples = [];
let stalls = [];
let startedAt = 0;
let timer = null;

/** Schedules the next sample: its lateness is measured against the time it was due. */
function schedule() {
  const dueAt = performance.now() + PERIOD_MS;
  timer = setTimeout(() => {
    const late = Math.max(0, performance.now() - dueAt);
    samples.push(late);
    if (late > STALL_MS) stalls.push(`${Math.round(late)} ms à t=${Math.round(dueAt - startedAt)} ms`);
    schedule();
  }, PERIOD_MS);
}

function percentile(sorted, rank) {
  if (sorted.length === 0) return 0;
  return sorted[Math.min(sorted.length - 1, Math.ceil((rank / 100) * sorted.length) - 1)];
}

function report() {
  const sorted = [...samples].sort((a, b) => a - b);
  const p50 = percentile(sorted, 50).toFixed(2);
  const p99 = percentile(sorted, 99).toFixed(2);
  const max = (sorted.at(-1) ?? 0).toFixed(2);
  console.log(`[orvex-j4-consumer] lag : p50=${p50} ms p99=${p99} ms max=${max} ms (${sorted.length} échantillons)`);
  if (stalls.length > 0) console.log(`[orvex-j4-consumer] lag : retards > ${STALL_MS} ms : ${stalls.join(", ")}`);
}

RegisterCommand(
  "orvexlag",
  (source, args) => {
    if (source !== CONSOLE_SOURCE) return;
    clearTimeout(timer);
    if (args[0] === "start") {
      samples = [];
      stalls = [];
      startedAt = performance.now();
      schedule();
      console.log("[orvex-j4-consumer] lag : mesure démarrée");
      return;
    }
    report();
  },
  true,
);
