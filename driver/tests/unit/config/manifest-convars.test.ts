// driver/tests/unit/config/manifest-convars.test.ts
// The convar_category block of fxmanifest.lua (FxDK project settings) must match the code.

import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { DEFAULT_SETTINGS, readSettings } from "../../../src/config/settings";

type Entry = { label: string; name: string; kind: string; fields: string[] };

const ROOT = resolve(__dirname, "../../../..");
const MANIFEST = readFileSync(resolve(ROOT, "fxmanifest.lua"), "utf8");
const CONVAR_DOC = readFileSync(resolve(ROOT, "docs/docs/guides/connection.md"), "utf8");

function readCategory(manifest: string): { title: string; entries: Entry[] } {
  const block = manifest.match(/^convar_category '([^']+)' \{\n([\s\S]*?)\n\}$/m);
  if (!block) throw new Error("fxmanifest.lua has no convar_category block");
  const entries: Entry[] = [];
  // Strings are quoted; CV_INT defaults and bounds are numbers, a CV_BOOL default a boolean (FxDK docs).
  const value = String.raw`'[^']*'|-?\d+|true|false`;
  const entryLine = new RegExp(String.raw`^\s*\{ ((?:${value})(?:, (?:${value}))*) \},?$`, "gm");
  for (const line of (block[2] ?? "").matchAll(entryLine)) {
    const values = [...(line[1] ?? "").matchAll(new RegExp(value, "g"))].map((m) => m[0].replace(/^'|'$/g, ""));
    const [label = "", name = "", kind = "", ...fields] = values;
    entries.push({ label, name, kind, fields });
  }
  return { title: block[1] ?? "", entries };
}

const category = readCategory(MANIFEST);
const byName = new Map(category.entries.map((entry) => [entry.name, entry]));

function entry(name: string): Entry {
  const found = byName.get(name);
  if (!found) throw new Error(`convar_category has no ${name}`);
  return found;
}

describe("fxmanifest.lua convar_category", () => {
  test("is the OrvexORM category and lists the main settings", () => {
    expect(category.title).toBe("OrvexORM");
    expect([...byName.keys()].sort()).toEqual(
      [
        "orvex_boot_wait_ms",
        "orvex_connection_string",
        "orvex_error_events",
        "orvex_large_result_rows",
        "orvex_query_timeout",
        "orvex_slow_query_ms",
        "orvex_transaction_timeout",
      ].sort(),
    );
  });

  test("never replicates nor publishes a convar ($ or # prefix)", () => {
    for (const { name } of category.entries) expect(name).toMatch(/^orvex_[a-z_]+$/);
  });

  test("masks the connection string and never pre-fills it", () => {
    expect(entry("orvex_connection_string").kind).toBe("CV_PASSWORD");
    expect(entry("orvex_connection_string").fields).toEqual([""]);
  });

  test("its defaults are the driver's defaults", () => {
    const values = (name: string): string => byName.get(name)?.fields[0] ?? "";
    expect(readSettings(values).settings).toEqual(DEFAULT_SETTINGS);
  });

  test("its bounds are the ones the driver accepts", () => {
    for (const name of [
      "orvex_query_timeout",
      "orvex_transaction_timeout",
      "orvex_boot_wait_ms",
      "orvex_large_result_rows",
    ]) {
      const { kind, fields } = entry(name);
      expect(kind).toBe("CV_INT");
      const [, min, max] = fields.map(Number);
      expect(min).toBeDefined();
      expect(max).toBeDefined();
      const only = (value: number) => (convar: string) => (convar === name ? String(value) : "");
      expect(() => readSettings(only(min as number))).not.toThrow();
      expect(() => readSettings(only(max as number))).not.toThrow();
      expect(() => readSettings(only((max as number) + 1))).toThrow();
    }
  });

  test("the ORM convars keep their defaults", () => {
    // Read by the ORM, not by readSettings: its bounds are checked here. A value <= 0 turns it off;
    // the maximum is one day, like orvex_query_timeout.
    expect(entry("orvex_slow_query_ms")).toMatchObject({ kind: "CV_INT", fields: ["0", "0", "86400000"] });
    expect(entry("orvex_error_events")).toMatchObject({ kind: "CV_BOOL", fields: ["true"] });
  });

  test("every listed convar is documented", () => {
    for (const { name } of category.entries) expect(CONVAR_DOC).toContain(`| \`${name}\` |`);
  });
});
