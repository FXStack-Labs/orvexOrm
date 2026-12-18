fx_version 'cerulean'
game 'common'
server_only 'yes'

name 'orvexorm'
version '2.0.0-rc.2'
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

lua54 'yes'
node_version '22'

dependencies {
    '/server:12913',
}

provide 'orvexorm'
