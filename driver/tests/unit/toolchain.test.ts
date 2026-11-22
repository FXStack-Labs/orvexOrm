// driver/tests/unit/toolchain.test.ts
// The local Bun against the pinned one (A-25): a diagnostic, never a failure.

import { describe, expect, test } from "bun:test";
import { bunVersionWarning } from "../../tooling/toolchain";

describe("bunVersionWarning", () => {
  test("silent when the running Bun is the packageManager one", () => {
    expect(bunVersionWarning("bun@1.4.4", "1.4.4")).toBeNull();
  });

  test("names both versions when they differ", () => {
    const warning = bunVersionWarning("bun@1.4.4", "1.4.5");
    expect(warning).toContain("1.4.5");
    expect(warning).toContain("bun@1.4.4");
    expect(warning).toStartWith("[OrvexORM] warning:");
  });

  test("warns when packageManager does not pin an exact Bun", () => {
    expect(bunVersionWarning(undefined, "1.4.4")).toContain("packageManager");
    expect(bunVersionWarning("npm@10.0.0", "1.4.4")).toContain("packageManager");
  });
});
