// driver/src/fivem/debug-convar.ts
// Sub-command `orvexorm debug` of the console command: shows and edits the convar
// orvex_debug, which every copy of the ORM reads at most once a second (utils/logger.lua).
// "true" or "1": debug on in every resource; "false" or "0": off; a comma-separated list
// of resource names: on in those only; empty: each resource follows its ORM.debug().
// The value holds resource names only: printing it reveals no secret.

export const DEBUG_CONVAR = "orvex_debug";

/** Read and write access to orvex_debug (GetConvar / SetConvar on FXServer). */
export interface DebugConvar {
  read(): string;
  write(value: string): void;
}

export const fivemDebugConvar: DebugConvar = {
  read: () => GetConvar(DEBUG_CONVAR, ""),
  write: (value) => SetConvar(DEBUG_CONVAR, value),
};

export const DEBUG_USAGE = "usage: orvexorm debug [add <resource> | remove <resource> | clear]";

const SWITCH_ON: ReadonlySet<string> = new Set(["true", "1"]);
const SWITCH_OFF: ReadonlySet<string> = new Set(["false", "0"]);
/** A resource name as the convar list can hold it: no comma, no space. */
const RESOURCE_NAME = /^[^\s,]+$/;

type Parsed = { kind: "empty" } | { kind: "on" } | { kind: "off" } | { kind: "list"; names: string[] };

/** Same reading as the ORM: trimmed, switches without regard to case, list entries trimmed. */
function parse(value: string): Parsed {
  const trimmed = value.trim();
  if (trimmed === "") return { kind: "empty" };
  const lowered = trimmed.toLowerCase();
  if (SWITCH_ON.has(lowered)) return { kind: "on" };
  if (SWITCH_OFF.has(lowered)) return { kind: "off" };
  const names = trimmed
    .split(",")
    .map((name) => name.trim())
    .filter((name) => name !== "");
  return { kind: "list", names };
}

function validName(name: string | undefined): name is string {
  return (
    name !== undefined &&
    RESOURCE_NAME.test(name) &&
    !SWITCH_ON.has(name.toLowerCase()) &&
    !SWITCH_OFF.has(name.toLowerCase())
  );
}

/** The new value of the convar, or a line saying why nothing changes. */
type Edit = { value: string } | { unchanged: string };

function add(current: Parsed, name: string): Edit {
  if (current.kind === "on") return { unchanged: `${DEBUG_CONVAR} is on for every resource: nothing to add` };
  if (current.kind !== "list") return { value: name };
  if (current.names.includes(name)) return { unchanged: `${name} is already in ${DEBUG_CONVAR}` };
  return { value: [...current.names, name].join(",") };
}

function remove(current: Parsed, name: string): Edit {
  if (current.kind === "on") {
    return { unchanged: `${DEBUG_CONVAR} is on for every resource: clear it, then add the resources to log` };
  }
  if (current.kind !== "list" || !current.names.includes(name)) {
    return { unchanged: `${name} is not in ${DEBUG_CONVAR}` };
  }
  // The last name out empties the convar: each resource follows its ORM.debug() again.
  return { value: current.names.filter((listed) => listed !== name).join(",") };
}

/** "orvex_debug: <value>", or what an empty convar means. */
function describe(value: string): string {
  const trimmed = value.trim();
  return trimmed === ""
    ? `${DEBUG_CONVAR}: empty (each resource follows its ORM.debug())`
    : `${DEBUG_CONVAR}: ${trimmed}`;
}

/**
 * Runs `orvexorm debug ...` (args without the leading "debug"). `origin` says who ran it
 * ("by resource x" or "from the console"), printed with every change.
 */
export function runDebugCommand(
  convar: DebugConvar,
  args: readonly string[],
  print: (line: string) => void,
  origin: () => string,
): void {
  const [action, name] = args;
  if (action === undefined) {
    print(describe(convar.read()));
    return;
  }
  let edit: Edit;
  if (action === "clear" && name === undefined) {
    edit = { value: "" };
  } else if ((action === "add" || action === "remove") && validName(name) && args.length === 2) {
    const current = parse(convar.read());
    edit = action === "add" ? add(current, name) : remove(current, name);
  } else {
    print(DEBUG_USAGE);
    return;
  }
  if ("unchanged" in edit) {
    print(edit.unchanged);
    return;
  }
  convar.write(edit.value);
  print(`${describe(edit.value)} (${origin()})`);
}
