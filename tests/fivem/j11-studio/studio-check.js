// tests/fivem/j11-studio/studio-check.js
// J11 check (docs/plan-2.0.md): the Studio HTTP API of a running FXServer, after `orvexj11`
// created the fixture tables and `orvexstudio` started the Studio. Reads, case-insensitive
// search, edits keyed by the primary key checked on the server, quoting of a mixed-case
// table, driver errors answered without the database's own text, and the column types of
// the J11 review (uuid and text equality, JSON and binary columns, generated columns,
// binary keys, relations the introspection does not list).
// Run: STUDIO_TOKEN=<orvex_studio_token> bun tests/fivem/j11-studio/studio-check.js

const BASE = process.env.STUDIO_URL ?? "http://127.0.0.1:30120/orvexorm";
const TOKEN = process.env.STUDIO_TOKEN ?? "";
const SERVER_TEXT = [/duplicate entry/i, /duplicate key value/i, /violates/i, /studio_users_name_key/i, /'Alice'/];

let failures = 0;

function print(line) {
  process.stdout.write(`${line}\n`);
}

function report(name, passed, detail) {
  if (!passed) failures += 1;
  print(`${passed ? "OK   " : "FAIL "} ${name}${detail ? ` : ${detail}` : ""}`);
}

async function call(method, path, body) {
  const response = await fetch(BASE + path, {
    method,
    headers: { "Content-Type": "application/json", "X-Studio-Token": TOKEN },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let payload = {};
  try {
    payload = JSON.parse(text);
  } catch {
    payload = {};
  }
  return { status: response.status, payload, text };
}

function rowsPath(table, params) {
  return `/api/tables/${table}/rows?${new URLSearchParams(params).toString()}`;
}

async function checkReads() {
  const connection = await call("GET", "/api/connection");
  report("connection names the dialect", connection.status === 200, connection.payload.dialect);

  const tables = await call("GET", "/api/tables");
  const names = tables.payload.tables ?? [];
  report(
    "table list",
    ["studio_users", "studio_inventory", "StudioMixed"].every((t) => names.includes(t)),
  );

  const schema = await call("GET", "/api/tables/studio_users/schema");
  const columns = schema.payload.schema ?? [];
  const byName = Object.fromEntries(columns.map((c) => [c.name, c]));
  report("schema: primary key", JSON.stringify(schema.payload.primaryKey) === '["id"]');
  report("schema: generated id", byName.id?.autoIncrement === true);
  report("schema: boolean column", byName.vip?.type === "boolean", byName.vip?.rawType);
  report(
    "schema: no raw DESCRIBE fields",
    columns.every((c) => c.Field === undefined && c.collation === undefined),
  );

  const like = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "name", filter_op: "LIKE", filter_val: "ALI" }),
  );
  report("LIKE search ignores case", like.payload.total === 1 && like.payload.rows?.[0]?.name === "Alice");

  const literal = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "name", filter_op: "LIKE", filter_val: "%_" }),
  );
  report("LIKE search matches % and _ literally", literal.payload.total === 1, String(literal.payload.total));

  const equal = await call("GET", rowsPath("studio_users", { filter_col: "name", filter_op: "=", filter_val: "BOB" }));
  report("equality on text ignores case", equal.payload.total === 1);

  const number = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "money", filter_op: ">=", filter_val: "10" }),
  );
  report("comparison on a number", number.payload.total === 2, String(number.payload.total));

  const sorted = await call("GET", rowsPath("studio_users", { sort: "money", dir: "desc", perPage: "2" }));
  report("sort and page size", sorted.payload.rows?.length === 2 && sorted.payload.rows[0].name === "Alice");

  const mixed = await call("GET", "/api/tables/StudioMixed/count");
  report("mixed-case table is quoted", mixed.status === 200 && mixed.payload.count === 1, mixed.text);

  const injected = await call("GET", "/api/tables/studio_users;--/count");
  report("unsafe table name refused", injected.status === 422);
}

async function checkEdits() {
  const inserted = await call("POST", "/api/tables/studio_users/rows", { data: { name: "carol", vip: 1, money: "7" } });
  const id = inserted.payload.insertId;
  report("insert returns the generated id", inserted.status === 200 && Number(id) > 0, inserted.text);

  const updated = await call("PUT", "/api/tables/studio_users/rows", {
    pk: { id },
    data: { money: "8", created_at: "2026-11-22 10:05:09" },
  });
  report("update by primary key", updated.status === 200 && updated.payload.affectedRows === 1, updated.text);

  const read = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "id", filter_op: "=", filter_val: String(id) }),
  );
  const row = read.payload.rows?.[0] ?? {};
  report("date round trip", row.created_at === "2026-11-22 10:05:09", row.created_at);
  report("checkbox value stored as boolean", row.vip === true, String(row.vip));

  const same = await call("PUT", "/api/tables/studio_users/rows", { pk: { id }, data: { money: "8" } });
  report("unchanged update still finds the row", same.status === 200 && same.payload.affectedRows === 1, same.text);

  const missing = await call("PUT", "/api/tables/studio_users/rows", { pk: { id: 999999 }, data: { money: "1" } });
  report("missing row is NOT_FOUND", missing.status === 404);

  const partial = await call("PUT", "/api/tables/studio_inventory/rows", { pk: { item_id: 1 }, data: { qty: 9 } });
  report("partial composite key refused", partial.status === 422);

  const notKey = await call("DELETE", "/api/tables/studio_users/rows", { pk: { name: "bob" } });
  report("non-key column refused as key", notKey.status === 422);

  const noKey = await call("DELETE", "/api/tables/studio_nokey/rows", { pk: { message: "same" } });
  report("table without primary key refused", noKey.status === 422);

  const composite = await call("PUT", "/api/tables/studio_inventory/rows", {
    pk: { item_id: 1, user_id: 2 },
    data: { qty: 9 },
  });
  report("full composite key updates one row", composite.status === 200 && composite.payload.affectedRows === 1);
  const others = await call(
    "GET",
    rowsPath("studio_inventory", { filter_col: "qty", filter_op: "=", filter_val: "3" }),
  );
  report("the other composite row is untouched", others.payload.total === 1);

  const duplicate = await call("PUT", "/api/tables/studio_users/rows", { pk: { id }, data: { name: "Alice" } });
  report("duplicate is a CONFLICT", duplicate.status === 409 && duplicate.payload.error?.reason === "UNIQUE_VIOLATION");
  report(
    "no database text in the response",
    !SERVER_TEXT.some((pattern) => pattern.test(duplicate.text)),
    duplicate.text,
  );
  report("no dbMessage field", !duplicate.text.includes("dbMessage"));

  const badType = await call("PUT", "/api/tables/studio_users/rows", { pk: { id }, data: { money: "lots" } });
  report(
    "invalid value refused without server text",
    badType.status === 422 && !/lots/.test(badType.text),
    badType.text,
  );

  const deleted = await call("DELETE", "/api/tables/studio_users/rows", { pk: { id } });
  report("delete by primary key", deleted.status === 200 && deleted.payload.affectedRows === 1);
}

async function checkColumnTypes() {
  const uuid = await call(
    "GET",
    rowsPath("studio_users", {
      filter_col: "token",
      filter_op: "=",
      filter_val: "0B5E1C9A-4F0E-4C7B-9A51-3D2F6E8B7C10",
    }),
  );
  report("equality on a uuid column", uuid.status === 200 && uuid.payload.total === 1, uuid.text);
  const notUuid = await call(
    "GET",
    rowsPath("studio_users", {
      filter_col: "token",
      filter_op: "!=",
      filter_val: "0b5e1c9a-4f0e-4c7b-9a51-3d2f6e8b7c10",
    }),
  );
  report("!= on a uuid column", notUuid.status === 200 && notUuid.payload.total === 0, notUuid.text);

  const text = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "bio", filter_op: "=", filter_val: "hello world" }),
  );
  report("equality on a text column ignores case", text.status === 200 && text.payload.total === 1, text.text);

  const jsonSort = await call("GET", rowsPath("studio_users", { sort: "meta" }));
  report("sorting on a JSON column is refused", jsonSort.status === 422, jsonSort.text);
  const jsonEqual = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "meta", filter_op: "=", filter_val: "{}" }),
  );
  report("equality on a JSON column is refused", jsonEqual.status === 422, jsonEqual.text);
  const jsonLike = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "meta", filter_op: "LIKE", filter_val: "level" }),
  );
  report("LIKE searches a JSON column", jsonLike.status === 200 && jsonLike.payload.total === 1, jsonLike.text);

  const binaryEqual = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "avatar", filter_op: "LIKE", filter_val: "a" }),
  );
  report("filtering a binary column by value is refused", binaryEqual.status === 422, binaryEqual.text);
  const binaryNull = await call("GET", rowsPath("studio_users", { filter_col: "avatar", filter_op: "IS NULL" }));
  report("IS NULL on a binary column", binaryNull.status === 200 && binaryNull.payload.total === 3, binaryNull.text);

  const schema = await call("GET", "/api/tables/studio_users/schema");
  const doubled = (schema.payload.schema ?? []).find((c) => c.name === "doubled");
  report("a generated column is flagged", doubled?.generated === true, JSON.stringify(doubled));
  const alice = await call(
    "GET",
    rowsPath("studio_users", { filter_col: "name", filter_op: "=", filter_val: "alice" }),
  );
  const aliceId = alice.payload.rows?.[0]?.id;
  const generated = await call("PUT", "/api/tables/studio_users/rows", { pk: { id: aliceId }, data: { doubled: 1 } });
  report("a generated column cannot be written", generated.status === 422, generated.text);

  const hashes = await call("GET", rowsPath("studio_hashes", {}));
  const digest = hashes.payload.rows?.[0]?.digest;
  report("a binary key is shown by its size", digest === "[binary, 2 bytes]", String(digest));
  const binaryKey = await call("DELETE", "/api/tables/studio_hashes/rows", { pk: { digest } });
  report("rows keyed by a binary column cannot be deleted", binaryKey.status === 422, binaryKey.text);

  const catalog = await call("GET", "/api/tables/pg_stat_activity/count");
  report("count of a relation the introspection does not list is 404", catalog.status === 404, catalog.text);
}

await checkReads();
await checkColumnTypes();
await checkEdits();
print(failures === 0 ? "ALL OK" : `${failures} FAILED`);
process.exit(failures === 0 ? 0 : 1);
