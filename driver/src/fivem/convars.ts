// driver/src/fivem/convars.ts
// Convar access. GetConvar returns the default for an unset convar.

export function readConvar(name: string): string {
  return GetConvar(name, "");
}

/** The game of the server: "gta5" (FiveM) or "rdr3" (RedM). GetGameName answers "fxserver" server side. */
export function readGameName(): string {
  return GetConvar("gamename", "gta5") || "gta5";
}
