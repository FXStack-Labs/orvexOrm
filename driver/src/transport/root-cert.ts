// driver/src/transport/root-cert.ts
// Reads the sslrootcert file named by the TLS policy. The path is relative to the
// orvexorm resource and, once symbolic links are resolved, must stay inside it.
// The resolved file is opened once, without following a link swapped in after the check
// (where O_NOFOLLOW exists), then checked and read from that handle with a size cap.

import { constants } from "node:fs";
import { type FileHandle, open, realpath } from "node:fs/promises";
import { sep } from "node:path";
import { type RootCert, rootCertFile, type TlsPolicy } from "../config/tls-policy";
import { DriverError } from "../protocol/envelope";

/** A PEM bundle of CA certificates is a few KiB; the public store is about 200 KiB. */
const MAX_ROOT_CERT_BYTES = 1024 * 1024;

const UNREADABLE = "the sslrootcert file cannot be read (path relative to the orvexorm resource)";
const OUTSIDE = "the sslrootcert file resolves outside the orvexorm resource";
const TOO_LARGE = "the sslrootcert file is larger than 1 MiB";

/** O_NOFOLLOW is undefined on Windows: there, the realpath check alone applies. */
const OPEN_FLAGS = constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0);

async function resolveInside(resourceDir: string, file: string): Promise<string> {
  let root: string;
  let target: string;
  try {
    root = await realpath(resourceDir);
    target = await realpath(file);
  } catch {
    throw new DriverError("CONFIG_INVALID", UNREADABLE);
  }
  if (!target.startsWith(root + sep)) throw new DriverError("CONFIG_INVALID", OUTSIDE);
  return target;
}

async function readCapped(handle: FileHandle): Promise<Buffer> {
  const stats = await handle.stat();
  if (!stats.isFile()) throw new DriverError("CONFIG_INVALID", UNREADABLE);
  if (stats.size > MAX_ROOT_CERT_BYTES) throw new DriverError("CONFIG_INVALID", TOO_LARGE);
  // One byte more than the cap: a file that grew after fstat is caught as well.
  const buffer = Buffer.alloc(MAX_ROOT_CERT_BYTES + 1);
  let length = 0;
  for (;;) {
    const { bytesRead } = await handle.read(buffer, length, buffer.length - length, null);
    if (bytesRead === 0) break;
    length += bytesRead;
    if (length > MAX_ROOT_CERT_BYTES) throw new DriverError("CONFIG_INVALID", TOO_LARGE);
  }
  return Buffer.from(buffer.subarray(0, length));
}

/**
 * The CA content, or undefined for "system" (Node's bundled Mozilla list plus
 * NODE_EXTRA_CA_CERTS, not the operating system's store) or no root certificate at all.
 */
export async function loadRootCert(resourceDir: string, rootCert: RootCert | null): Promise<Buffer | undefined> {
  if (rootCert === null) return undefined;
  const file = rootCertFile(resourceDir, rootCert);
  if (file === null) return undefined;
  const target = await resolveInside(resourceDir, file);
  let handle: FileHandle;
  try {
    handle = await open(target, OPEN_FLAGS);
  } catch {
    throw new DriverError("CONFIG_INVALID", UNREADABLE);
  }
  try {
    return await readCapped(handle);
  } catch (error) {
    throw error instanceof DriverError ? error : new DriverError("CONFIG_INVALID", UNREADABLE);
  } finally {
    await handle.close();
  }
}

/**
 * The CA of a TLS policy, read on first need and kept; a failed read is retried on the next
 * call (the file may be fixed meanwhile).
 */
export function lazyRootCert(resourceDir: string, policy: TlsPolicy): () => Promise<Buffer | undefined> {
  const rootCert = policy.mode === "none" ? null : policy.rootCert;
  let pending: Promise<Buffer | undefined> | null = null;
  return () => {
    pending ??= loadRootCert(resourceDir, rootCert).catch((error: unknown) => {
      pending = null;
      throw error;
    });
    return pending;
  };
}
