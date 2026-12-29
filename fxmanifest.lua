fx_version 'cerulean'
game 'common'
server_only 'yes'

name 'orvexorm'
version '2.0.0'
author 'Orvex'
description 'Lightweight ORM for FiveM and RedM with its own MySQL, MariaDB and PostgreSQL driver'

server_scripts {
    'dist/orvex-driver.js',

    'utils/sql_lexer.lua',
    'utils/sql_written_tables.lua',
    'utils/helpers.lua',
    'utils/profiler.lua',
    'utils/bound_values.lua',
    'utils/serializer.lua',
    'utils/validator.lua',
    'utils/cache.lua',
    'utils/errors.lua',
    'utils/logger.lua',

    'database/result.lua',
    'database/dialects/raw_sql.lua',
    'database/dialects/shared.lua',
    'database/dialects/mysql_introspect.lua',
    'database/dialects/mysql_schema.lua',
    'database/dialects/mysql.lua',
    'database/dialects/postgres_index_names.lua',
    'database/dialects/postgres_schema.lua',
    'database/dialects/postgres.lua',
    'database/dialect.lua',
    'database/driver_await.lua',
    'database/driver.lua',
    'database/driver_session.lua',
    'database/adapter.lua',

    'core/schema.lua',
    'core/query/typed.lua',
    'core/query/statements.lua',
    'core/query.lua',
    'core/builder/conditions.lua',
    'core/builder/where.lua',
    'core/builder/clauses.lua',
    'core/builder/sql.lua',
    'core/builder/fetch.lua',
    'core/builder/scan.lua',
    'core/builder.lua',
    'core/relations.lua',
    'core/transaction.lua',
    'core/migration/columns.lua',
    'core/migration/table_builder.lua',
    'core/migration/schema_builder.lua',
    'core/migration/tracking.lua',
    'core/migration/step.lua',
    'core/migration.lua',
    'core/introspect.lua',
    'core/model/hooks.lua',
    'core/model/write.lua',
    'core/model/instance_columns.lua',
    'core/model/instance.lua',
    'core/model/querying.lua',
    'core/model/crud.lua',
    'core/model/relations.lua',
    'core/model/nested.lua',
    'core/model.lua',
    'core/interactive.lua',
    'core/shutdown.lua',
    'core/orm.lua',

    'lib/export.lua',
    'lib/studio/json.lua',
    'lib/studio/request.lua',
    'lib/studio/token.lua',
    'lib/studio/response.lua',
    'lib/studio/limits.lua',
    'lib/studio/network.lua',
    'lib/studio/db.lua',
    'lib/studio/schema.lua',
    'lib/studio/statements.lua',
    'lib/studio/api.lua',
    'lib/studio/session.lua',
    'lib/studio/command.lua',
    'lib/studio.lua',
}

-- Deprecated since FXServer runs every Lua script as 5.4 (June 2025), but still needed on the
-- older artifacts the minimum build below admits.
lua54 'yes'
node_version '22'

dependencies {
    '/server:12913',
}

-- FxDK project settings. Plain `set` convars: no `$` (replicated) nor `#` (server list).
-- Defaults and bounds typed as the convar kind (numbers for CV_INT, a boolean for CV_BOOL).
convar_category 'OrvexORM' {
    'Configuration',
    {
        { 'Connection string', 'orvex_connection_string', 'CV_PASSWORD', '' },
        { 'Query timeout (ms, 0 = off)', 'orvex_query_timeout', 'CV_INT', 60000, 0, 86400000 },
        { 'Transaction timeout (ms)', 'orvex_transaction_timeout', 'CV_INT', 30000, 1000, 300000 },
        { 'Startup wait for the database (ms)', 'orvex_boot_wait_ms', 'CV_INT', 60000, 0, 600000 },
        { 'Slow query threshold (ms, 0 = off)', 'orvex_slow_query_ms', 'CV_INT', 0, 0, 86400000 },
        { 'Large result warning (rows, 0 = off)', 'orvex_large_result_rows', 'CV_INT', 10000, 0, 10000000 },
        { 'Error events', 'orvex_error_events', 'CV_BOOL', true },
    }
}

