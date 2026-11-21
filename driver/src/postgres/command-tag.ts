// driver/src/postgres/command-tag.ts
// CommandComplete tag → affectedRows: rows found by INSERT, UPDATE, DELETE, MERGE and
// COPY (the same meaning as CLIENT_FOUND_ROWS on MySQL); 0 for anything else, a SELECT
// included, as MySQL reports for a result set.

const COUNTED_VERBS: ReadonlySet<string> = new Set(["INSERT", "UPDATE", "DELETE", "MERGE", "COPY"]);
const COUNT = /^[0-9]+$/;

export function affectedRowsOf(tag: string): number {
  const words = tag.split(" ");
  const verb = words[0] ?? "";
  const last = words.at(-1) ?? "";
  if (!COUNTED_VERBS.has(verb) || words.length < 2 || !COUNT.test(last)) return 0;
  return Number(last);
}
