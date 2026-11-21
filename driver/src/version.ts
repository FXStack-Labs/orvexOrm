// driver/src/version.ts
// The build replaces __ORVEX_VERSION__ with the version read from fxmanifest.lua.

declare const __ORVEX_VERSION__: string | undefined;

const DEV_VERSION = "0.0.0-dev";

export const DRIVER_VERSION: string = typeof __ORVEX_VERSION__ === "string" ? __ORVEX_VERSION__ : DEV_VERSION;
