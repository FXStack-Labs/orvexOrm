/**
 * Versions shown by the docs. fxmanifest.lua is the single source of the version
 * (the release workflow checks the tag against it).
 *
 * - Stable manifest ("2.0.0"): the current docs are labelled with that version.
 * - Pre-release manifest ("2.0.0-rc.1", "2.1.0-dev"): the current docs describe
 *   the coming version and are labelled "2.0 (préversion)" / "2.0 (pre-release)",
 *   never with the previous stable version. The docs of the latest stable
 *   release (first "## [X.Y.Z]" section of CHANGELOG.md) must stay reachable as a
 *   versioned snapshot (docs/versions.json), checked by stableVersionsToKeep.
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
const RELEASED_SECTION = /^## \[(\d+\.\d+\.\d+)\]/m;
const MAJOR_MINOR = /^(\d+)\.(\d+)\./;

const PRE_RELEASE_WORD: Record<DocsLocale, string> = {
  fr: "préversion",
  en: "pre-release",
};

export function parseManifestVersion(manifest: string): string {
  const version = manifest.match(MANIFEST_VERSION_LINE)?.[1];
  if (!version) throw new Error(`No "version '...'" line found in ${MANIFEST_PATH}`);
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
  if (!isPreRelease(manifestVersion)) return manifestVersion;
  const match = manifestVersion.match(MAJOR_MINOR);
  if (!match) throw new Error(`Version ${manifestVersion} is not MAJOR.MINOR.PATCH[-PRERELEASE]`);
  return `${match[1]}.${match[2]} (${PRE_RELEASE_WORD[locale]})`;
}

/** Stable versions missing from docs/versions.json while the manifest is a pre-release. */
export function stableVersionsToKeep(
  manifestVersion: string,
  latestStable: string,
  snapshots: readonly string[],
): string[] {
  if (!isPreRelease(manifestVersion)) return [];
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
