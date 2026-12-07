import { describe, expect, test } from "bun:test";
import { findLegacyDriverMentions, isLegacyMentionAllowed, LEGACY_COMPAT_MARKER } from "./check-legacy-drivers";

describe("isLegacyMentionAllowed", () => {
  test("allows the migration guide in both locales", () => {
    expect(isLegacyMentionAllowed("docs/migration-2.0.md")).toBe(true);
    expect(isLegacyMentionAllowed("i18n/fr/docusaurus-plugin-content-docs/current/migration-2.0.md")).toBe(true);
  });

  test("allows the frozen 1.3.0 docs in both locales", () => {
    expect(isLegacyMentionAllowed("versioned_docs/version-1.3.0/installation.md")).toBe(true);
    expect(isLegacyMentionAllowed("i18n/fr/docusaurus-plugin-content-docs/version-1.3.0/installation.md")).toBe(true);
  });

  test("rejects every other current page and the homepage", () => {
    expect(isLegacyMentionAllowed("docs/installation.md")).toBe(false);
    expect(isLegacyMentionAllowed("i18n/fr/docusaurus-plugin-content-docs/current/introduction.md")).toBe(false);
    expect(isLegacyMentionAllowed("src/pages/index.tsx")).toBe(false);
    expect(isLegacyMentionAllowed("i18n/fr/code.json")).toBe(false);
  });
});

describe("findLegacyDriverMentions", () => {
  test("reports each line that names oxmysql or mysql-async, any case", () => {
    const text = "line one\nruns on OxMySQL\nfine\nor mysql-async too\n";
    expect(findLegacyDriverMentions("docs/intro.md", text)).toEqual([
      "docs/intro.md:2: runs on OxMySQL",
      "docs/intro.md:4: or mysql-async too",
    ]);
  });

  test("reports the other spellings of the 1.x connectors", () => {
    const text = "mysql_async\nMySQL Async\nghmattimysql\n";
    expect(findLegacyDriverMentions("docs/intro.md", text)).toEqual([
      "docs/intro.md:1: mysql_async",
      "docs/intro.md:2: MySQL Async",
      "docs/intro.md:3: ghmattimysql",
    ]);
  });

  test("accepts a line that carries the compatibility marker", () => {
    const line = `Si ta chaîne vient d'oxmysql, elle est lue. ${LEGACY_COMPAT_MARKER}`;
    expect(findLegacyDriverMentions("docs/installation.md", `${line}\nruns on oxmysql\n`)).toEqual([
      "docs/installation.md:2: runs on oxmysql",
    ]);
  });

  test("ignores the mysql_connection_string convar and other MySQL words", () => {
    expect(findLegacyDriverMentions("docs/a.md", "set mysql_connection_string\nMySQL 8.4\nmysql2\n")).toEqual([]);
  });

  test("reports nothing for an allowed page", () => {
    expect(findLegacyDriverMentions("docs/migration-2.0.md", "replace oxmysql\n")).toEqual([]);
  });
});
