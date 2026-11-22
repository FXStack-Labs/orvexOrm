// driver/tests/support/fivem-shim.ts
// Minimal stand-in for the FiveM server globals used by the driver.

export type RegisteredExport = (...args: unknown[]) => unknown;

export type FiveMShim = {
  readonly registered: Map<string, RegisteredExport>;
  readonly scheduledTicks: string[];
  /** Handlers registered with on(event, handler). */
  readonly eventHandlers: Map<string, Array<(...args: unknown[]) => void>>;
  /** Commands registered with RegisterCommand, with their restricted flag. */
  readonly commands: Map<
    string,
    { handler: (source: number, args: string[], raw: string) => void; restricted: boolean }
  >;
  /** Calls every handler of an event, as FXServer would. */
  emit(event: string, ...args: unknown[]): void;
  setInvokingResource(resource: string | null): void;
  /** GetResourceState of a resource ("started" when never set). */
  setResourceState(resource: string, state: string): void;
  /** Makes every later ScheduleResourceTick call throw this error. */
  failResourceTick(error: Error): void;
  /** Sets the value GetConvar returns for a convar (unset convars return the default). */
  setConvar(name: string, value: string): void;
  uninstall(): void;
};

export const CURRENT_RESOURCE = "orvexorm";

const SHIMMED_GLOBALS = [
  "exports",
  "GetConvar",
  "GetCurrentResourceName",
  "GetInvokingResource",
  "GetResourceState",
  "GetResourcePath",
  "ScheduleResourceTick",
  "RegisterCommand",
  "on",
] as const;

type GlobalBag = Record<string, unknown>;

export function installFiveMShim(): FiveMShim {
  const bag = globalThis as unknown as GlobalBag;
  const previous = new Map(SHIMMED_GLOBALS.map((name) => [name, bag[name]]));
  const registered = new Map<string, RegisteredExport>();
  const scheduledTicks: string[] = [];
  let invokingResource: string | null = null;
  let tickError: Error | null = null;
  const convars = new Map<string, string>();
  const resourceStates = new Map<string, string>();
  const eventHandlers = new Map<string, Array<(...args: unknown[]) => void>>();
  const commands: FiveMShim["commands"] = new Map();

  bag.exports = (name: string, handler: RegisteredExport) => {
    registered.set(name, handler);
  };
  bag.GetConvar = (name: string, fallback: string) => convars.get(name) ?? fallback;
  bag.GetCurrentResourceName = () => CURRENT_RESOURCE;
  bag.GetInvokingResource = () => invokingResource;
  bag.GetResourcePath = () => "/resources/orvexorm";
  bag.GetResourceState = (resource: string) => resourceStates.get(resource) ?? "started";
  bag.on = (event: string, handler: (...args: unknown[]) => void) => {
    eventHandlers.set(event, [...(eventHandlers.get(event) ?? []), handler]);
  };
  bag.RegisterCommand = (
    name: string,
    handler: (source: number, args: string[], raw: string) => void,
    restricted: boolean,
  ) => {
    commands.set(name, { handler, restricted });
  };
  bag.ScheduleResourceTick = (resource: string) => {
    if (tickError !== null) throw tickError;
    scheduledTicks.push(resource);
  };

  return {
    registered,
    scheduledTicks,
    eventHandlers,
    commands,
    emit(event, ...args) {
      for (const handler of eventHandlers.get(event) ?? []) handler(...args);
    },
    setInvokingResource(resource) {
      invokingResource = resource;
    },
    setResourceState(resource, state) {
      resourceStates.set(resource, state);
    },
    failResourceTick(error) {
      tickError = error;
    },
    setConvar(name, value) {
      convars.set(name, value);
    },
    uninstall() {
      for (const [name, value] of previous) {
        if (value === undefined) delete bag[name];
        else bag[name] = value;
      }
    },
  };
}
