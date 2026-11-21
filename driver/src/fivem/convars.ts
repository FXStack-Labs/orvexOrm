// driver/src/fivem/convars.ts
// Convar access. GetConvar returns the default for an unset convar.

export function readConvar(name: string): string {
  return GetConvar(name, "");
}
