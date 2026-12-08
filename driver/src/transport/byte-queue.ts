// driver/src/transport/byte-queue.ts
// Received chunks kept as they arrived: bytes are copied only once a whole frame is there,
// so an announced length never causes an allocation before the data is received.
// take copies exactly the bytes it returns; peek merges the leading chunks it needs, once,
// and later peeks re-copy nothing. A header split across reads must not make each later
// chunk re-copy the whole queue (risk R5, event loop).

/** Consumed chunks are dropped from the array once this many have piled up at its head. */
const COMPACT_AFTER = 1024;

export class ByteQueue {
  private chunks: Buffer[] = [];
  /** Index of the first unconsumed chunk (avoids an O(n) shift per take). */
  private head = 0;
  private total = 0;

  get length(): number {
    return this.total;
  }

  push(chunk: Buffer): void {
    if (chunk.length === 0) return;
    this.chunks.push(chunk);
    this.total += chunk.length;
  }

  /**
   * The first `count` bytes without consuming them; count must be <= length. When they
   * span several chunks, only those leading chunks are merged, and the merge is kept so
   * the next peek is free.
   */
  peek(count: number): Buffer {
    const first = this.chunks[this.head];
    if (first !== undefined && first.length >= count) return first.subarray(0, count);
    let end = this.head;
    let gathered = 0;
    while (gathered < count && end < this.chunks.length) {
      gathered += this.chunks[end]?.length ?? 0;
      end += 1;
    }
    const merged = Buffer.concat(this.chunks.slice(this.head, end), gathered);
    this.chunks.splice(this.head, end - this.head, merged);
    return merged.subarray(0, count);
  }

  /** Removes and returns the first `count` bytes; count must be <= length. */
  take(count: number): Buffer {
    const out: Buffer[] = [];
    let missing = count;
    while (missing > 0) {
      const chunk = this.chunks[this.head];
      if (chunk === undefined) break;
      if (chunk.length <= missing) {
        out.push(chunk);
        this.head += 1;
        missing -= chunk.length;
      } else {
        out.push(chunk.subarray(0, missing));
        this.chunks[this.head] = chunk.subarray(missing);
        missing = 0;
      }
    }
    this.total -= count - missing;
    this.compact();
    return out.length === 1 && out[0] !== undefined ? out[0] : Buffer.concat(out, count - missing);
  }

  private compact(): void {
    if (this.head === this.chunks.length) {
      this.chunks = [];
      this.head = 0;
    } else if (this.head >= COMPACT_AFTER) {
      this.chunks = this.chunks.slice(this.head);
      this.head = 0;
    }
  }
}
