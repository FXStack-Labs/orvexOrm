// driver/src/session/tombstones.ts
// Traces of ended sessions (CONTEXT.md, « pierre tombale »): a late call learns that its
// session expired (SESSION_EXPIRED) or ended (rollback answers alreadyClosed) instead of
// SESSION_NOT_FOUND. Bounded in number and in age.

export type EndReason = "closed" | "expired" | "ownerStopped";

export type Tombstone = { readonly owner: string; readonly reason: EndReason; readonly at: number };

export const MAX_TOMBSTONES = 4096;
export const TOMBSTONE_TTL_MS = 600_000;

export class Tombstones {
  private readonly entries = new Map<string, Tombstone>();

  constructor(private readonly now: () => number) {}

  add(id: string, owner: string, reason: EndReason): void {
    this.entries.delete(id);
    this.entries.set(id, { owner, reason, at: this.now() });
    // Map order is insertion order: the oldest goes first.
    while (this.entries.size > MAX_TOMBSTONES) {
      const oldest = this.entries.keys().next().value;
      if (oldest === undefined) break;
      this.entries.delete(oldest);
    }
  }

  get(id: string): Tombstone | undefined {
    const entry = this.entries.get(id);
    if (entry === undefined) return undefined;
    if (this.now() - entry.at > TOMBSTONE_TTL_MS) {
      this.entries.delete(id);
      return undefined;
    }
    return entry;
  }

  clear(): void {
    this.entries.clear();
  }
}
