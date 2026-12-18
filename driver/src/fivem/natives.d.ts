// driver/src/fivem/natives.d.ts
// FiveM server natives used by the driver. Only what the code calls is declared.
// `exports` is not declared here: @types/node already types the global as `any`,
// so src/index.ts reads it through globalThis with the FiveMExports type.

export type ExportHandler = (...args: unknown[]) => unknown;

/** FiveM `exports(name, fn)`: registers a function callable as exports.<resource>:<name>. */
export type FiveMExports = (name: string, handler: ExportHandler) => void;

declare global {
  function GetCurrentResourceName(): string;
  /** Value of a server convar, or defaultValue when it is not set. */
  function GetConvar(name: string, defaultValue: string): string;
  /** Sets a server convar, as `set name value` in the console would. */
  function SetConvar(name: string, value: string): void;
  /** Name of the resource that called the current export, or null/"" when there is none. */
  function GetInvokingResource(): string | null;
  /** "started", "starting", "stopping", "stopped", "missing"... */
  function GetResourceState(resourceName: string): string;
  /** Absolute path of a resource folder. */
  function GetResourcePath(resourceName: string): string;
  /** Registers a handler for a local event (onResourceStop...). */
  function on(eventName: string, handler: (...args: unknown[]) => void): void;
  /**
   * Registers a console / chat command. `restricted`: only principals with the ACE
   * command.<name> may run it (the server console always can).
   */
  function RegisterCommand(
    name: string,
    handler: (source: number, args: string[], raw: string) => void,
    restricted: boolean,
  ): void;
  /** Asks the runtime to tick the resource so pending promise results reach Lua promptly. */
  function ScheduleResourceTick(resourceName: string): void;
}
