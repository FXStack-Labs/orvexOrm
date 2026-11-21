// driver/tests/unit/transport/root-cert.test.ts

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { loadRootCert } from "../../../src/transport/root-cert";

let base = "";
let resource = "";

beforeAll(async () => {
  base = await mkdtemp(join(tmpdir(), "orvex-rootcert-"));
  resource = join(base, "orvexorm");
  await mkdir(join(resource, "certs"), { recursive: true });
  await writeFile(join(resource, "certs", "ca.pem"), "CA CONTENT");
  await writeFile(join(base, "outside.pem"), "OUTSIDE");
  await symlink(join(base, "outside.pem"), join(resource, "certs", "escape.pem"));
  await symlink(join(resource, "certs", "ca.pem"), join(resource, "inside-link.pem"));
  await writeFile(join(resource, "certs", "huge.pem"), Buffer.alloc(1024 * 1024 + 1, 0x41));
  await mkdir(join(resource, "certs", "folder.pem"));
});

afterAll(async () => {
  await rm(base, { recursive: true, force: true });
});

describe("loadRootCert", () => {
  test("no root certificate, or the system store: nothing to read", async () => {
    expect(await loadRootCert(resource, null)).toBeUndefined();
    expect(await loadRootCert(resource, { kind: "system" })).toBeUndefined();
  });

  test("reads a file relative to the resource", async () => {
    expect((await loadRootCert(resource, { kind: "file", path: "certs/ca.pem" }))?.toString()).toBe("CA CONTENT");
  });

  test("follows a symbolic link that stays inside the resource", async () => {
    expect((await loadRootCert(resource, { kind: "file", path: "inside-link.pem" }))?.toString()).toBe("CA CONTENT");
  });

  test("a symbolic link leaving the resource is CONFIG_INVALID", async () => {
    await expect(loadRootCert(resource, { kind: "file", path: "certs/escape.pem" })).rejects.toMatchObject({
      code: "CONFIG_INVALID",
    });
  });

  test("a missing file is CONFIG_INVALID without the path in the message", async () => {
    const error = await loadRootCert(resource, { kind: "file", path: "certs/missing.pem" }).catch((caught) => caught);
    expect(error).toMatchObject({ code: "CONFIG_INVALID" });
    expect((error as Error).message).not.toContain("missing.pem");
  });

  test("a file larger than 1 MiB is CONFIG_INVALID", async () => {
    await expect(loadRootCert(resource, { kind: "file", path: "certs/huge.pem" })).rejects.toMatchObject({
      code: "CONFIG_INVALID",
    });
  });

  test("a directory is CONFIG_INVALID", async () => {
    await expect(loadRootCert(resource, { kind: "file", path: "certs/folder.pem" })).rejects.toMatchObject({
      code: "CONFIG_INVALID",
    });
  });
});
