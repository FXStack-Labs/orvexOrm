/**
 * Versions shown by the docs. fxmanifest.lua is the single source of the version
 * (the release workflow checks the tag against it).
 *
 * Policy: docs/adr/0012-versions-de-la-doc.md.
 * - Stable manifest ("2.0.0"): the current docs are labelled with that version.
 * - Pre-release manifest: the current docs describe the coming version, never
 *   labelled with the previous stable version. "2.0.0-rc.1" and "2.1.0-dev" give
 *   "2.0 (préversion)" / "2.1 (pre-release)"; a patch pre-release ("2.0.1-dev")
 *   keeps its full base version, "2.0.1 (préversion)".
 * - Pre-release of a new major version: the docs of the latest stable release
 *   (first "## [X.Y.Z]" section of CHANGELOG.md) must stay reachable as a
 *   versioned snapshot (docs/versions.json), checked by stableVersionsToKeep. A
 *   pre-release of the same major version needs no snapshot.
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

export type DocsLocale = "fr" | "en";

const DOCS_DIR = join(dirname(fileURLToPath(import.meta.url)), "..");
const REPO_DIR = join(DOCS_DIR, "..");
const MANIFEST_PATH = join(REPO_DIR, "fxmanifest.lua");
const CHANGELOG_PATH = join(REPO_DIR, "CHANGELOG.md");
const VERSIONS_PATH = join(DOCS_DIR, "versions.json");

const MANIFEST_VERSION_LINE = /^version '([^']+)'$/m;
/** Same rule as the tag check of .github/workflows/release.yml. */
const RELEASE_VERSION = /^(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.]+)?$/;
const RELEASED_SECTION = /^## \[(\d+\.\d+\.\d+)\]/m;

const PRE_RELEASE_WORD: Record<DocsLocale, string> = {
  fr: "préversion",
  en: "pre-release",
};

interface VersionParts {
  major: string;
  minor: string;
  patch: string;
}

function splitVersion(version: string): VersionParts {
  const [, major, minor, patch] = version.match(RELEASE_VERSION) ?? [];
  if (major === undefined || minor === undefined || patch === undefined) {
    throw new Error(`Version ${JSON.stringify(version)} is not MAJOR.MINOR.PATCH[-PRERELEASE]`);
  }
  return { major, minor, patch };
}

/** The version is written into the HTML of every page: only a release.yml version passes. */
export function parseManifestVersion(manifest: string): string {
  const version = manifest.match(MANIFEST_VERSION_LINE)?.[1];
  if (!version) throw new Error(`No "version '...'" line found in ${MANIFEST_PATH}`);
  splitVersion(version);
  return version;
}

export function parseLatestStableVersion(changelog: string): string {
  const version = changelog.match(RELEASED_SECTION)?.[1];
  if (!version) throw new Error(`No "## [X.Y.Z]" section found in ${CHANGELOG_PATH}`);
  return version;
}

export function isPreRelease(version: string): boolean {
  return version.includes("-");
}

export function currentDocsLabel(manifestVersion: string, locale: DocsLocale): string {
  const { major, minor, patch } = splitVersion(manifestVersion);
  if (!isPreRelease(manifestVersion)) return manifestVersion;
  const base = patch === "0" ? `${major}.${minor}` : `${major}.${minor}.${patch}`;
  return `${base} (${PRE_RELEASE_WORD[locale]})`;
}

/** Stable versions missing from docs/versions.json during a pre-release of a new major version. */
export function stableVersionsToKeep(
  manifestVersion: string,
  latestStable: string,
  snapshots: readonly string[],
): string[] {
  if (!isPreRelease(manifestVersion)) return [];
  if (splitVersion(manifestVersion).major === splitVersion(latestStable).major) return [];
  return snapshots.includes(latestStable) ? [] : [latestStable];
}

export function readManifestVersion(): string {
  return parseManifestVersion(readFileSync(MANIFEST_PATH, "utf8"));
}

export function readLatestStableVersion(): string {
  return parseLatestStableVersion(readFileSync(CHANGELOG_PATH, "utf8"));
}

export function readVersionSnapshots(): string[] {
  try {
    return JSON.parse(readFileSync(VERSIONS_PATH, "utf8")) as string[];
  } catch (error: unknown) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw error;
  }
}

export function readCurrentDocsLabel(locale: DocsLocale): string {
  return currentDocsLabel(readManifestVersion(), locale);
}
