// driver/tests/unit/config/tls-policy.test.ts

import { describe, expect, test } from "bun:test";
import { join } from "node:path";
import type { Endpoint } from "../../../src/config/connection-string";
import {
  type EncryptedMode,
  type EncryptedPolicy,
  type RootCert,
  resolveTlsPolicy,
  rootCertFile,
  type SslMode,
  tlsConnectOptions,
} from "../../../src/config/tls-policy";
import { DriverError } from "../../../src/protocol/envelope";

const LOCAL: Endpoint = { kind: "tcp", host: "localhost", port: 3306 };
const REMOTE: Endpoint = { kind: "tcp", host: "db.example.com", port: 3306 };
const SOCKET: Endpoint = { kind: "socket", path: "/var/run/mysqld/mysqld.sock", port: 3306 };
const CA_FILE: RootCert = { kind: "file", path: "certs/ca.pem" };

function codeOf(run: () => unknown): string {
  try {
    run();
  } catch (error) {
    if (error instanceof DriverError) return error.code;
    throw error;
  }
  return "no error";
}

function errorOf(run: () => unknown): DriverError {
  try {
    run();
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a DriverError");
}

// ─── sslmode table ───

type Row = readonly [string, Endpoint, SslMode | undefined, string];

const TABLE: readonly Row[] = [
  ["local", LOCAL, undefined, "none"],
  ["local", LOCAL, "disable", "none"],
  ["local", LOCAL, "allow", "none"],
  ["local", LOCAL, "prefer", "none"],
  ["local", LOCAL, "require", "require"],
  ["local", LOCAL, "verify-ca", "verify-ca"],
  ["local", LOCAL, "verify-full", "verify-full"],
  ["remote", REMOTE, undefined, "verify-full"],
  ["remote", REMOTE, "disable", "TLS_REQUIRED"],
  ["remote", REMOTE, "allow", "TLS_REQUIRED"],
  ["remote", REMOTE, "prefer", "TLS_REQUIRED"],
  ["remote", REMOTE, "require", "require"],
  ["remote", REMOTE, "verify-ca", "verify-ca"],
  ["remote", REMOTE, "verify-full", "verify-full"],
  ["socket", SOCKET, undefined, "none"],
  ["socket", SOCKET, "disable", "none"],
  ["socket", SOCKET, "verify-full", "none"],
];

describe("resolveTlsPolicy: sslmode table", () => {
  test.each(TABLE)("%s host, sslmode %s → %s", (_kind, endpoint, sslmode, expected) => {
    const rootCert = sslmode === "verify-ca" ? CA_FILE : null;
    const run = () => resolveTlsPolicy({ endpoint, sslmode, rootCert });
    if (expected === "TLS_REQUIRED") {
      expect(codeOf(run)).toBe("TLS_REQUIRED");
      return;
    }
    expect(run().policy.mode).toBe(expected as "none");
  });

  test("marks the policy local or remote", () => {
    expect(resolveTlsPolicy({ endpoint: LOCAL, sslmode: undefined, rootCert: null }).policy.local).toBe(true);
    expect(resolveTlsPolicy({ endpoint: SOCKET, sslmode: undefined, rootCert: null }).policy.local).toBe(true);
    expect(resolveTlsPolicy({ endpoint: REMOTE, sslmode: undefined, rootCert: null }).policy.local).toBe(false);
  });

  test.each(["localhost.", "127.1", "0.0.0.0", "::ffff:127.0.0.1", "10.0.0.5", "mysql"])(
    "an ambiguous or private host (%s) is remote and needs TLS",
    (host) => {
      const endpoint: Endpoint = { kind: "tcp", host, port: 3306 };
      expect(resolveTlsPolicy({ endpoint, sslmode: undefined, rootCert: null }).policy.mode).toBe("verify-full");
      expect(codeOf(() => resolveTlsPolicy({ endpoint, sslmode: "disable", rootCert: null }))).toBe("TLS_REQUIRED");
    },
  );

  test("the TLS_REQUIRED message explains the fix without naming the host", () => {
    const error = errorOf(() => resolveTlsPolicy({ endpoint: REMOTE, sslmode: "prefer", rootCert: null }));
    expect(error.code).toBe("TLS_REQUIRED");
    expect(error.message).toContain("sslmode");
    expect(error.message).not.toContain("db.example.com");
  });
});

describe("resolveTlsPolicy: policy shape for the transport (J2)", () => {
  test("a local TCP host in clear text must check the loopback peer", () => {
    expect(resolveTlsPolicy({ endpoint: LOCAL, sslmode: undefined, rootCert: null }).policy).toEqual({
      mode: "none",
      local: true,
      verified: false,
      peerCheck: "loopback",
    });
  });

  test("a local socket needs no peer check", () => {
    expect(resolveTlsPolicy({ endpoint: SOCKET, sslmode: undefined, rootCert: null }).policy).toEqual({
      mode: "none",
      local: true,
      verified: false,
      peerCheck: "unix-socket",
    });
  });

  test.each([
    [REMOTE, "verify-full", null, true, "none"],
    [REMOTE, "verify-ca", CA_FILE, true, "none"],
    [REMOTE, "require", null, false, "none"],
    [LOCAL, "require", null, false, "loopback"],
    [LOCAL, "verify-full", null, true, "loopback"],
  ] as const)("%o sslmode=%s → verified %s, peerCheck %s", (endpoint, sslmode, rootCert, verified, peerCheck) => {
    const { policy } = resolveTlsPolicy({ endpoint, sslmode, rootCert });
    expect(policy).toMatchObject({ verified, peerCheck });
  });

  // 'localhost' resolved outside the loopback (test lookup) → TLS_REQUIRED before any credential:
  // covered at connection level in tests/unit/mysql/connection-transport.test.ts.
});

describe("resolveTlsPolicy: root certificate rules (libpq)", () => {
  test.each([
    ["verify-ca without sslrootcert", REMOTE, "verify-ca", null],
    ["verify-ca with the system store", REMOTE, "verify-ca", { kind: "system" }],
    ["require with the system store", REMOTE, "require", { kind: "system" }],
    ["local verify-ca without sslrootcert", LOCAL, "verify-ca", null],
  ] as const)("%s → CONFIG_INVALID", (_name, endpoint, sslmode, rootCert) => {
    const error = errorOf(() => resolveTlsPolicy({ endpoint, sslmode, rootCert }));
    expect(error.code).toBe("CONFIG_INVALID");
    expect(error.message).toContain("sslrootcert");
  });

  test.each([undefined, "verify-full"] as const)("the system store is accepted with sslmode %s", (sslmode) => {
    const { policy } = resolveTlsPolicy({ endpoint: REMOTE, sslmode, rootCert: { kind: "system" } });
    expect(policy).toMatchObject({ mode: "verify-full", rootCert: { kind: "system" } });
  });

  test("warns that sslrootcert is ignored when the connection is not encrypted", () => {
    const { policy, warnings } = resolveTlsPolicy({ endpoint: LOCAL, sslmode: undefined, rootCert: CA_FILE });
    expect(policy.mode).toBe("none");
    expect(warnings).toEqual([expect.stringContaining("sslrootcert")]);
    expect(warnings.join()).not.toContain("certs/ca.pem");
  });
});

describe("resolveTlsPolicy: root certificate and warnings", () => {
  test("keeps the root certificate for the verifying modes", () => {
    const { policy } = resolveTlsPolicy({ endpoint: REMOTE, sslmode: "verify-ca", rootCert: CA_FILE });
    expect(policy).toEqual({ mode: "verify-ca", local: false, verified: true, peerCheck: "none", rootCert: CA_FILE });
  });

  test("require with a root certificate file verifies the chain, like libpq", () => {
    const { policy } = resolveTlsPolicy({ endpoint: REMOTE, sslmode: "require", rootCert: CA_FILE });
    expect(policy.mode).toBe("verify-ca");
  });

  test("warns once that require does not verify the certificate", () => {
    const { warnings } = resolveTlsPolicy({ endpoint: REMOTE, sslmode: "require", rootCert: null });
    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toContain("sslmode=require");
  });

  test("warns that TLS is ignored on a local socket", () => {
    const { warnings } = resolveTlsPolicy({ endpoint: SOCKET, sslmode: "require", rootCert: null });
    expect(warnings).toHaveLength(1);
    expect(warnings[0]).toContain("socket");
  });

  test("has no warning for the default policies", () => {
    expect(resolveTlsPolicy({ endpoint: REMOTE, sslmode: undefined, rootCert: null }).warnings).toEqual([]);
    expect(resolveTlsPolicy({ endpoint: LOCAL, sslmode: undefined, rootCert: null }).warnings).toEqual([]);
  });
});

// ─── Node TLS options ───

function policyOf(mode: EncryptedMode, rootCert: RootCert | null): EncryptedPolicy {
  return { mode, local: false, verified: mode !== "require", peerCheck: "none", rootCert };
}

describe("tlsConnectOptions", () => {
  test("verify-full checks the chain and the host name, TLS 1.2 or later", () => {
    const options = tlsConnectOptions(policyOf("verify-full", null), "db.example.com");
    expect(options).toMatchObject({
      rejectUnauthorized: true,
      minVersion: "TLSv1.2",
      host: "db.example.com",
      servername: "db.example.com",
    });
    expect(options.checkServerIdentity).toBeUndefined();
    expect(options.ca).toBeUndefined();
  });

  test("does not send a server name for an IP address", () => {
    const v4 = tlsConnectOptions(policyOf("verify-full", null), "10.0.0.5");
    const v6 = tlsConnectOptions(policyOf("verify-full", null), "2001:db8::10");
    expect(v4.servername).toBeUndefined();
    expect(v6.servername).toBeUndefined();
  });

  test("always passes the host, so an upgraded socket checks the IP against the certificate", () => {
    expect(tlsConnectOptions(policyOf("verify-full", null), "10.0.0.5").host).toBe("10.0.0.5");
    expect(tlsConnectOptions(policyOf("verify-full", null), "2001:db8::10").host).toBe("2001:db8::10");
  });

  test("refuses verify-ca without the CA content", () => {
    expect(errorOf(() => tlsConnectOptions(policyOf("verify-ca", CA_FILE), "10.0.0.5")).code).toBe("INTERNAL_ERROR");
  });

  test("refuses a root certificate file whose content was not given", () => {
    expect(errorOf(() => tlsConnectOptions(policyOf("verify-full", CA_FILE), "db.example.com")).code).toBe(
      "INTERNAL_ERROR",
    );
  });

  test("verify-ca checks the chain but skips the host name", () => {
    const ca = Buffer.from("-----BEGIN CERTIFICATE-----");
    const options = tlsConnectOptions(policyOf("verify-ca", CA_FILE), "10.0.0.5", ca);
    expect(options.rejectUnauthorized).toBe(true);
    expect(options.ca).toBe(ca);
    expect(options.checkServerIdentity?.("10.0.0.5", {} as never)).toBeUndefined();
  });

  test("require encrypts without verification", () => {
    const options = tlsConnectOptions(policyOf("require", null), "db.example.com");
    expect(options).toMatchObject({ rejectUnauthorized: false, minVersion: "TLSv1.2" });
  });
});

// ─── sslrootcert path ───

describe("rootCertFile", () => {
  const RESOURCE = "/srv/fx/resources/orvexorm";

  test("resolves a relative path inside the resource", () => {
    expect(rootCertFile(RESOURCE, CA_FILE)).toBe(join(RESOURCE, "certs/ca.pem"));
  });

  test("returns null for the system store", () => {
    expect(rootCertFile(RESOURCE, { kind: "system" })).toBeNull();
  });
});
