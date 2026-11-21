// driver/src/postgres/auth/one-at-a-time.ts
// Runs asynchronous tasks one after the other. SCRAM key derivations (pbkdf2, up to
// 1,000,000 iterations chosen by the server) go through one queue per driver, so a hostile
// server cannot fill the libuv threadpool that FXServer shares with file and DNS work.

export class OneAtATime {
  private tail: Promise<unknown> = Promise.resolve();

  run<T>(task: () => Promise<T>): Promise<T> {
    const result = this.tail.then(task, task);
    this.tail = result.catch(() => undefined);
    return result;
  }
}
