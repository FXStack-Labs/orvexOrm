// driver/tooling/toolchain.ts
// The Bun of the CI is packageManager in driver/package.json (setup-bun reads it). A local
// build under another Bun may give another bundle than the CI's: warn, never fail (A-25).

const PINNED_BUN = /^bun@(\d+\.\d+\.\d+)$/;

/** A warning when `running` is not the Bun pinned by `packageManager`, else null. */
export function bunVersionWarning(packageManager: string | undefined, running: string): string | null {
  const pinned = PINNED_BUN.exec(packageManager ?? "")?.[1];
  if (pinned === undefined) {
    return `[OrvexORM] warning: driver/package.json packageManager should pin an exact Bun (bun@X.Y.Z), found "${packageManager ?? ""}"`;
  }
  if (pinned === running) return null;
  return `[OrvexORM] warning: Bun ${running} is running, the CI builds with ${packageManager}: the bundle may differ from the CI's (install Bun ${pinned})`;
}
