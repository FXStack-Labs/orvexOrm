/**
 * Guard (ARGUS A-06): the 2.0 docs and homepage must not present OrvexORM as
 * running on oxmysql, mysql-async or ghmattimysql. Only the migration guide (both
 * locales) and the frozen 1.3.0 docs may name them freely. Elsewhere, a short
 * compatibility sentence for 1.x users may name them when its line carries
 * LEGACY_COMPAT_MARKER (an MDX comment, invisible on the page).
 *
 * Usage: bun run check:legacy   (exits with 1 when a page names them)
 */
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const DOCS_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const LEGACY_DRIVER = /oxmysql|mysql[-_ ]async|ghmattimysql/i;
export const LEGACY_COMPAT_MARKER = "{/* legacy-driver: compat 1.x */}";
const ALLOWED_PATHS = [
  /(^|\/)migration-2\.0\.mdx?$/,
  /^versioned_docs\/version-1\.3\.0\//,
  /^i18n\/[^/]+\/docusaurus-plugin-content-docs\/version-1\.3\.0\//,
];
/** Current docs, their translations, the homepage and the site config. */
const CHECKED_ROOTS = ["docs", "i18n", "src", "docusaurus.config.ts"];
const CHECKED_EXTENSION = /\.(mdx?|tsx?|json)$/;

export function isLegacyMentionAllowed(path: string): boolean {
  return ALLOWED_PATHS.some((pattern) => pattern.test(path));
}

export function findLegacyDriverMentions(path: string, text: string): string[] {
  if (isLegacyMentionAllowed(path)) return [];
  return text
    .split("\n")
    .flatMap((line, index) =>
      LEGACY_DRIVER.test(line) && !line.includes(LEGACY_COMPAT_MARKER) ? [`${path}:${index + 1}: ${line.trim()}`] : [],
    );
}

function listCheckedFiles(): string[] {
  return CHECKED_ROOTS.flatMap((root) => {
    const absolute = join(DOCS_ROOT, root);
    if (CHECKED_EXTENSION.test(root)) return [root];
    return readdirSync(absolute, { recursive: true, encoding: "utf8" })
      .filter((path) => CHECKED_EXTENSION.test(path))
      .map((path) => relative(DOCS_ROOT, join(absolute, path)));
  });
}

if (import.meta.main) {
  const problems = listCheckedFiles().flatMap((path) =>
    findLegacyDriverMentions(path, readFileSync(join(DOCS_ROOT, path), "utf8")),
  );
  if (problems.length > 0) {
    process.stderr.write(
      `oxmysql / mysql-async / ghmattimysql named outside migration-2.0, the 1.3.0 docs and marked compatibility lines:\n${problems.join("\n")}\n`,
    );
    process.exit(1);
  }
  process.stdout.write("No oxmysql / mysql-async / ghmattimysql mention outside migration-2.0, the 1.3.0 docs and marked compatibility lines.\n");
}
