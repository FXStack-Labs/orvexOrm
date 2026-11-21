// driver/tests/unit/protocol/lru.test.ts

import { describe, expect, test } from "bun:test";
import { LruCache } from "../../../src/protocol/lru";

describe("LruCache", () => {
  test("evicts the least recently used entry beyond its capacity", () => {
    const evicted: string[] = [];
    const cache = new LruCache<string, number>(2, (_value, key) => evicted.push(key));
    cache.set("a", 1);
    cache.set("b", 2);
    expect(cache.get("a")).toBe(1);
    cache.set("c", 3);
    expect(evicted).toEqual(["b"]);
    expect(cache.get("b")).toBeUndefined();
    expect(cache.size).toBe(2);
  });

  test("replacing a key evicts its previous value", () => {
    const evicted: number[] = [];
    const cache = new LruCache<string, number>(2, (value) => evicted.push(value));
    cache.set("a", 1);
    cache.set("a", 2);
    expect(evicted).toEqual([1]);
    expect(cache.get("a")).toBe(2);
  });

  test("delete removes without calling onEvict; clear empties", () => {
    const evicted: number[] = [];
    const cache = new LruCache<string, number>(4, (value) => evicted.push(value));
    cache.set("a", 1);
    cache.set("b", 2);
    expect(cache.delete("a")).toBe(true);
    expect(cache.delete("a")).toBe(false);
    cache.clear();
    expect(cache.size).toBe(0);
    expect(evicted).toEqual([]);
  });

  test("refuses a capacity below 1", () => {
    expect(() => new LruCache<string, number>(0, () => undefined)).toThrow();
  });
});
