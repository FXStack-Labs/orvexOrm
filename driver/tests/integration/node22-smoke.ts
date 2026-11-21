// driver/tests/integration/node22-smoke.ts
// Same connection code under Node 22 (the FXServer runtime): bundled by node22-smoke.sh,
// run in a node:22 container on the host network. Prints one line per check.

import {
  CA,
  connectAndPing,
  defaultUser,
  hostUrl,
  localUrl,
  MYSQL_SERVERS,
  MYSQL_SOCKET,
  MYSQL84_UNNAMED_IP,
  NATIVE,
  NO_TLS_SERVER,
  OTHER_CA,
  remoteUrl,
  type Server,
  SHA2,
  TLS_SERVERS,
} from "./servers";

type Check = { readonly name: string; readonly run: () => Promise<string> };

async function expectCode(promise: Promise<unknown>, code: string): Promise<string> {
  try {
    await promise;
  } catch (error) {
    const actual = (error as { code?: string }).code;
    if (actual === code) return code;
    throw new Error(`expected ${code}, got ${actual}`);
  }
  throw new Error(`expected ${code}, got a connection`);
}

async function expectMethod(url: string, method: string): Promise<string> {
  const actual = (await connectAndPing(url)).authMethod;
  if (actual !== method) throw new Error(`expected ${method}, got ${actual}`);
  return actual;
}

async function tlsOf(url: string): Promise<string> {
  return `tls=${(await connectAndPing(url)).tls}`;
}

/** node22-smoke.sh flushes the privileges first: the first sha2 login of each server is cold. */
function sha2Checks(server: Server): Check[] {
  const name = server.service;
  return [
    {
      name: `${name} sha2 local (cold cache)`,
      run: () => expectMethod(localUrl(server, SHA2), "caching_sha2_password/full-rsa"),
    },
    {
      name: `${name} sha2 local (warm cache)`,
      run: () => expectMethod(localUrl(server, SHA2), "caching_sha2_password/fast"),
    },
  ];
}

function matrixChecks(server: Server): Check[] {
  const name = server.service;
  const user = defaultUser(server);
  return [
    { name: `${name} local clear`, run: () => tlsOf(localUrl(server, user)) },
    {
      name: `${name} remote verify-full + CA`,
      run: () => tlsOf(remoteUrl(server, user, `sslmode=verify-full&${CA}`)),
    },
    { name: `${name} remote verify-ca + CA`, run: () => tlsOf(remoteUrl(server, user, `sslmode=verify-ca&${CA}`)) },
    { name: `${name} remote require`, run: () => tlsOf(remoteUrl(server, user, "sslmode=require")) },
    {
      name: `${name} remote default`,
      run: () => expectCode(connectAndPing(remoteUrl(server, user)), "TLS_CERT_INVALID"),
    },
    {
      name: `${name} remote other CA`,
      run: () =>
        expectCode(connectAndPing(remoteUrl(server, user, `sslmode=verify-ca&${OTHER_CA}`)), "TLS_CERT_INVALID"),
    },
    {
      name: `${name} wrong password`,
      run: () => expectCode(connectAndPing(localUrl(server, { user: user.user, password: "x" })), "AUTH_FAILED"),
    },
  ];
}

function otherChecks(): Check[] {
  return [
    {
      name: "mysql84 sha2 unix socket",
      run: async () =>
        (await connectAndPing(`mysql://${SHA2.user}:${SHA2.password}@localhost/orvex_test?socketPath=${MYSQL_SOCKET}`))
          .authMethod,
    },
    {
      name: "mysql84 verify-full on an address the certificate does not name",
      run: () =>
        expectCode(connectAndPing(hostUrl(MYSQL84_UNNAMED_IP, SHA2, `sslmode=verify-full&${CA}`)), "TLS_CERT_INVALID"),
    },
    {
      name: "mysql84 verify-ca on that address",
      run: () => tlsOf(hostUrl(MYSQL84_UNNAMED_IP, SHA2, `sslmode=verify-ca&${CA}`)),
    },
    {
      name: "mariadb114-notls remote",
      run: () => expectCode(connectAndPing(remoteUrl(NO_TLS_SERVER, NATIVE)), "TLS_UNAVAILABLE"),
    },
  ];
}

function checksFor(): Check[] {
  return [...MYSQL_SERVERS.flatMap(sha2Checks), ...TLS_SERVERS.flatMap(matrixChecks), ...otherChecks()];
}

async function main(): Promise<void> {
  let failed = 0;
  process.stdout.write(`node ${process.versions.node}\n`);
  for (const check of checksFor()) {
    try {
      process.stdout.write(`ok   ${check.name}: ${await check.run()}\n`);
    } catch (error) {
      failed += 1;
      process.stdout.write(`FAIL ${check.name}: ${(error as Error).message}\n`);
    }
  }
  process.exit(failed === 0 ? 0 : 1);
}

void main();
