import { describe, expect, test } from "bun:test";
import {
  currentDocsLabel,
  isPreRelease,
  parseLatestStableVersion,
  parseManifestVersion,
  stableVersionsToKeep,
} from "./orvex-version";

const MANIFEST = "fx_version 'cerulean'\ngame 'common'\n\nname 'orvexorm'\nauthor 'x'\nversion '2.0.0-rc.1'\n";

const CHANGELOG = [
  "# Changelog",
  "",
  "## [Non publié]",
  "",
  "## [2.0.0-rc.1] - 2026-11-22",
  "",
  "## [1.3.0] - 2026-11-10",
  "",
  "## [1.2.1] - 2026-08-19",
].join("\n");

describe("parseManifestVersion", () => {
  test("reads the version line of fxmanifest.lua", () => {
    expect(parseManifestVersion(MANIFEST)).toBe("2.0.0-rc.1");
  });

  test("throws when the manifest has no version line", () => {
    expect(() => parseManifestVersion("fx_version 'cerulean'\n")).toThrow(/version/);
  });
});

describe("parseLatestStableVersion", () => {
  test("skips [Non publié] and pre-release sections", () => {
    expect(parseLatestStableVersion(CHANGELOG)).toBe("1.3.0");
  });

  test("throws when no stable section exists", () => {
    expect(() => parseLatestStableVersion("## [Non publié]\n## [2.0.0-rc.1] - 2026-11-22\n")).toThrow(/X\.Y\.Z/);
  });
});

describe("currentDocsLabel", () => {
  test("labels a stable manifest with its own version", () => {
    expect(currentDocsLabel("2.0.0", "fr")).toBe("2.0.0");
    expect(currentDocsLabel("2.0.0", "en")).toBe("2.0.0");
  });

  test("labels a pre-release as MAJOR.MINOR (préversion) in French", () => {
    expect(currentDocsLabel("2.0.0-rc.1", "fr")).toBe("2.0 (préversion)");
  });

  test("labels a pre-release as MAJOR.MINOR (pre-release) in English", () => {
    expect(currentDocsLabel("2.0.0-rc.1", "en")).toBe("2.0 (pre-release)");
    expect(currentDocsLabel("2.1.0-dev", "en")).toBe("2.1 (pre-release)");
  });

  test("never labels a pre-release with the previous stable version", () => {
    expect(currentDocsLabel("2.0.0-rc.1", "fr")).not.toBe("1.3.0");
  });
});

describe("isPreRelease", () => {
  test("is true for a version with a suffix", () => {
    expect(isPreRelease("2.0.0-rc.1")).toBe(true);
    expect(isPreRelease("2.0.0")).toBe(false);
  });
});

describe("stableVersionsToKeep", () => {
  test("keeps the latest stable docs reachable while the manifest is a pre-release", () => {
    expect(stableVersionsToKeep("2.0.0-rc.1", "1.3.0", ["1.3.0"])).toEqual([]);
    expect(stableVersionsToKeep("2.0.0-rc.1", "1.3.0", [])).toEqual(["1.3.0"]);
  });

  test("asks for nothing once the manifest is stable", () => {
    expect(stableVersionsToKeep("2.0.0", "1.3.0", [])).toEqual([]);
  });
});
