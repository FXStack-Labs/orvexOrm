// driver/src/protocol/lru.ts
// Least-recently-used cache with an eviction callback (prepared statements, plan §2.2).

export class LruCache<K, V> {
  private readonly entries = new Map<K, V>();

  constructor(
    private readonly capacity: number,
    private readonly onEvict: (value: V, key: K) => void,
  ) {
    if (!Number.isInteger(capacity) || capacity < 1) throw new RangeError("LRU capacity must be a positive integer");
  }

  get size(): number {
    return this.entries.size;
  }

  /** The value, marked as the most recently used. */
  get(key: K): V | undefined {
    const value = this.entries.get(key);
    if (value === undefined) return undefined;
    this.entries.delete(key);
    this.entries.set(key, value);
    return value;
  }

  /** Stores the value; a replaced value and the least recently used one beyond capacity are evicted. */
  set(key: K, value: V): void {
    const previous = this.entries.get(key);
    this.entries.delete(key);
    if (previous !== undefined) this.onEvict(previous, key);
    this.entries.set(key, value);
    while (this.entries.size > this.capacity) this.evictOldest();
  }

  /** Removes the entry without calling onEvict. */
  delete(key: K): boolean {
    return this.entries.delete(key);
  }

  /** Forgets every entry without calling onEvict. */
  clear(): void {
    this.entries.clear();
  }

  private evictOldest(): void {
    const oldest = this.entries.keys().next();
    if (oldest.done) return;
    const value = this.entries.get(oldest.value) as V;
    this.entries.delete(oldest.value);
    this.onEvict(value, oldest.value);
  }
}
