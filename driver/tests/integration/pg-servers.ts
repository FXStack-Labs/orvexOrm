// driver/tests/integration/pg-servers.ts
// PostgreSQL test databases of driver/tests/docker/compose.yml (start them with tests/docker/up.sh).

import { connect } from "node:net";
import { join } from "node:path";
import { loadDriverConfig, requireConfig } from "../../src/config/load";
import { connectPostgres, type PostgresConnection } from "../../src/postgres/connection";
import { postgresConnectParams } from "../../src/postgres/params";
import { loadRootCert } from "../../src/transport/root-cert";
import { DOCKER_DIR } from "./servers";

export type PgServer = {
  readonly service: string;
  readonly major: number;
  /** Published on 127.0.0.1 (local host). */
  readonly localPort: number;
  /** Address on the compose bridge (remote host), port 5432. */
  readonly bridgeIp: string;
};

export const PG_SERVERS: readonly PgServer[] = [
  { service: "postgres14", major: 14, localPort: 35414, bridgeIp: "10.213.84.140" },
  { service: "postgres17", major: 17, localPort: 35417, bridgeIp: "10.213.84.170" },
];

export const PG_DATABASE = "orvex_test";

export type PgCredentials = { readonly user: string; readonly password: string };

export const SCRAM: PgCredentials = { user: "orvex_scram", password: "scram-secret" };
export const MD5: PgCredentials = { user: "orvex_md5", password: "md5-secret" };
export const CLEAR: PgCredentials = { user: "orvex_clear", password: "clear-secret" };
export const PG_TLS_ONLY: PgCredentials = { user: "orvex_tlsonly", password: "tls-secret" };
/** Role whose default turns standard_conforming_strings off. */
export const SC_OFF: PgCredentials = { user: "orvex_scoff", password: "scoff-secret" };

function suffix(query: string): string {
  return query === "" ? "" : `?${query}`;
}

export function pgLocalUrl(server: PgServer, who: PgCredentials = SCRAM, query = ""): string {
  return `postgres://${who.user}:${encodeURIComponent(who.password)}@127.0.0.1:${server.localPort}/${PG_DATABASE}${suffix(query)}`;
}

export function pgRemoteUrl(server: PgServer, who: PgCredentials = SCRAM, query = ""): string {
  return `postgres://${who.user}:${encodeURIComponent(who.password)}@${server.bridgeIp}:5432/${PG_DATABASE}${suffix(query)}`;
}

/** Full path of the production code: convar → configuration → TLS policy → CA file → connection. */
export async function connectPgUrl(url: string, convars: Record<string, string> = {}): Promise<PostgresConnection> {
  const values: Record<string, string> = { orvex_connection_string: url, ...convars };
  const config = requireConfig(loadDriverConfig((name) => values[name] ?? ""));
  const ca = await loadRootCert(DOCKER_DIR, config.tls.mode === "none" ? null : config.tls.rootCert);
  return connectPostgres(postgresConnectParams(config, ca));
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

export async function assertPgServersUp(): Promise<void> {
  for (const server of PG_SERVERS) {
    if (!(await reachable("127.0.0.1", server.localPort)) || !(await reachable(server.bridgeIp, 5432))) {
      throw new Error(`test database ${server.service} is not reachable: run driver/tests/docker/up.sh first`);
    }
  }
}

/** Runs SQL as the postgres superuser inside the container (test setup only). */
export function runPgAsSuperuser(service: string, sql: string): void {
  const run = Bun.spawnSync([
    "docker",
    "compose",
    "-f",
    join(DOCKER_DIR, "compose.yml"),
    "exec",
    "-T",
    service,
    "psql",
    "-v",
    "ON_ERROR_STOP=1",
    "-qU",
    "postgres",
    "-d",
    PG_DATABASE,
    "-c",
    sql,
  ]);
  if (run.exitCode !== 0) throw new Error(`${sql} failed on ${service}: ${run.stderr.toString()}`);
}
