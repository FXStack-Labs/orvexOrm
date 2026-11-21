// driver/src/fivem/log.ts
// The driver's only console sink. Callers pass messages that never contain secrets.

export type Logger = {
  warn(message: string): void;
  error(message: string): void;
};

const PREFIX = "[OrvexORM]";

/** Writes to the FXServer console, which receives console.warn/console.error of the JS runtime. */
export const consoleLogger: Logger = {
  warn(message) {
    // biome-ignore lint/suspicious/noConsole: the FXServer console is the driver's log sink.
    console.warn(`${PREFIX} ${message}`);
  },
  error(message) {
    // biome-ignore lint/suspicious/noConsole: the FXServer console is the driver's log sink.
    console.error(`${PREFIX} ${message}`);
  },
};
