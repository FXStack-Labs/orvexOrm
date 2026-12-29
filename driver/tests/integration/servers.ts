// driver/tests/integration/servers.ts
// Test databases of driver/tests/docker/compose.yml (start them with tests/docker/up.sh).

import { connect } from "node:net";
import { join, resolve } from "node:path";
import { loadDriverConfig, requireConfig } from "../../src/config/load";
import { connectMysql, type MysqlConnection } from "../../src/mysql/connection";
import { mysqlConnectParams } from "../../src/mysql/params";
import { loadRootCert } from "../../src/transport/root-cert";

/** sslrootcert paths of the URLs are relative to this folder, as they are to the resource in FiveM. */
export const DOCKER_DIR = resolve(__dirname, "../docker");
const COMPOSE_FILE = join(DOCKER_DIR, "compose.yml");
export const MYSQL_SOCKET = join(DOCKER_DIR, "run/mysql84/mysqld.sock");

export type Server = {
  readonly service: string;
  readonly flavor: "mysql" | "mariadb";
  readonly versionPrefix: string;
  /** Published on 127.0.0.1 (local host). */
  readonly localPort: number;
  /** Address on the compose bridge (remote host), port 3306. */
  readonly bridgeIp: string;
};

export const MYSQL80: Server = {
  service: "mysql80",
  flavor: "mysql",
  versionPrefix: "8.0.",
  localPort: 33080,
  bridgeIp: "10.213.84.80",
};

export const MYSQL84: Server = {
  service: "mysql84",
  flavor: "mysql",
  versionPrefix: "8.4.",
  localPort: 33084,
  bridgeIp: "10.213.84.84",
};

export const MYSQL_SERVERS: readonly Server[] = [MYSQL80, MYSQL84];

/** Second address of mysql84, on a bridge the test certificate does not name. */
export const MYSQL84_UNNAMED_IP = "10.213.85.84";

export const TLS_SERVERS: readonly Server[] = [
  ...MYSQL_SERVERS,
  { service: "mariadb104", flavor: "mariadb", versionPrefix: "10.4.", localPort: 33104, bridgeIp: "10.213.84.104" },
  { service: "mariadb114", flavor: "mariadb", versionPrefix: "11.4.", localPort: 33114, bridgeIp: "10.213.84.114" },
];

export const NO_TLS_SERVER: Server = {
  service: "mariadb114-notls",
  flavor: "mariadb",
  versionPrefix: "11.4.",
  localPort: 33115,
  bridgeIp: "10.213.84.115",
};

export const DATABASE = "orvex_test";
export const CA = "sslrootcert=certs/ca.pem";
export const OTHER_CA = "sslrootcert=certs/other-ca.pem";

export type Credentials = { readonly user: string; readonly password: string };

export const NATIVE: Credentials = { user: "orvex_native", password: "native-secret" };
export const SHA2: Credentials = { user: "orvex_sha2", password: "sha2-secret" };
export const TLS_ONLY: Credentials = { user: "orvex_tlsonly", password: "tls-secret" };

/** User created with the server's default plugin: caching_sha2_password on MySQL 8. */
export function defaultUser(server: Server): Credentials {
  return server.flavor === "mysql" ? SHA2 : NATIVE;
}

export function localUrl(server: Server, who: Credentials, query = ""): string {
  const suffix = query === "" ? "" : `?${query}`;
  return `mysql://${who.user}:${encodeURIComponent(who.password)}@127.0.0.1:${server.localPort}/${DATABASE}${suffix}`;
}

export function remoteUrl(server: Server, who: Credentials, query = ""): string {
  return hostUrl(server.bridgeIp, who, query);
}

/** Remote URL on any address of the bridges, port 3306. */
export function hostUrl(host: string, who: Credentials, query = ""): string {
  const suffix = query === "" ? "" : `?${query}`;
  return `mysql://${who.user}:${encodeURIComponent(who.password)}@${host}:3306/${DATABASE}${suffix}`;
}

/** Full path of the production code: convar → configuration → TLS policy → CA file → connection. */
export async function connectUrl(url: string): Promise<MysqlConnection> {
  const config = requireConfig(loadDriverConfig((name) => (name === "orvex_connection_string" ? url : "")));
  const ca = await loadRootCert(DOCKER_DIR, config.tls.mode === "none" ? null : config.tls.rootCert);
  return connectMysql(mysqlConnectParams(config, ca));
}

/** Connects, pings, closes; returns what the connection reported. */
export async function connectAndPing(url: string): Promise<MysqlConnection> {
  const connection = await connectUrl(url);
  try {
    await connection.ping();
  } finally {
    connection.close();
  }
  return connection;
}

/** Empties the caching_sha2_password cache, so the next login needs a full authentication. */
export function flushPrivileges(service: string): void {
  runAsRoot(service, "FLUSH PRIVILEGES");
}

/** Runs one SQL statement as root inside the container (test setup only). */
export function runAsRoot(service: string, sql: string): void {
  // The MariaDB 11 images no longer have a client named mysql.
  const client = service.startsWith("mariadb") ? "mariadb" : "mysql";
  const run = Bun.spawnSync([
    "docker",
    "compose",
    "-f",
    COMPOSE_FILE,
    "exec",
    "-T",
    service,
    client,
    "-uroot",
    "-porvex-root",
    "-e",
    sql,
  ]);
  if (run.exitCode !== 0) throw new Error(`${sql} failed on ${service}: ${run.stderr.toString()}`);
}

function reachable(host: string, port: number): Promise<boolean> {
  return new Promise((done) => {
    const socket = connect({ host, port });
    socket.setTimeout(1000);
    socket.once("connect", () => {
      socket.destroy();
      done(true);
    });
    socket.once("error", () => done(false));
    socket.once("timeout", () => {
      socket.destroy();
      done(false);
    });
  });
}

export async function assertServersUp(): Promise<void> {
  for (const server of [...TLS_SERVERS, NO_TLS_SERVER]) {
    if (!(await reachable("127.0.0.1", server.localPort)) || !(await reachable(server.bridgeIp, 3306))) {
      throw new Error(`test database ${server.service} is not reachable: run driver/tests/docker/up.sh first`);
    }
  }
  if (!(await reachable(MYSQL84_UNNAMED_IP, 3306))) {
    throw new Error("the second address of mysql84 is not reachable: run driver/tests/docker/up.sh first");
  }
}
