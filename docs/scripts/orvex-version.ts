/**
 * Reads the OrvexORM version shown by the docs. fxmanifest.lua is the single
 * source of the version (the release workflow checks the tag against it), but
 * between releases main carries a pre-release such as "2.0.0-dev": the docs then
 * show the latest released version, the first "## [X.Y.Z]" section of CHANGELOG.md.
 */
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const REPO_DIR = join(dirname(fileURLToPath(import.meta.url)), "../..");
const MANIFEST_PATH = join(REPO_DIR, "fxmanifest.lua");
const CHANGELOG_PATH = join(REPO_DIR, "CHANGELOG.md");

const MANIFEST_VERSION_LINE = /^version '([^']+)'$/m;
const RELEASED_SECTION = /^## \[(\d+\.\d+\.\d+)\]/m;

function readManifestVersion(): string {
  const version = readFileSync(MANIFEST_PATH, "utf8").match(MANIFEST_VERSION_LINE)?.[1];
  if (!version) throw new Error(`No "version '...'" line found in ${MANIFEST_PATH}`);
  return version;
}

function readLatestReleasedVersion(): string {
  const version = readFileSync(CHANGELOG_PATH, "utf8").match(RELEASED_SECTION)?.[1];
  if (!version) throw new Error(`No "## [X.Y.Z]" section found in ${CHANGELOG_PATH}`);
  return version;
}

function isPreRelease(version: string): boolean {
  return version.includes("-");
}

export function readOrvexVersion(): string {
  const manifestVersion = readManifestVersion();
  return isPreRelease(manifestVersion) ? readLatestReleasedVersion() : manifestVersion;
}
