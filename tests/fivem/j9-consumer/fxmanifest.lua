-- tests/fivem/j9-consumer/fxmanifest.lua
-- J9 check (docs/plan-2.0.md): after the switch-over, a consumer resource runs the whole ORM
-- through import.lua and the default adapter, with no oxmysql or mysql-async on the server,
-- against the database of orvex_connection_string. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j9-consumer'
description 'OrvexORM J9 check: CRUD on the bundled driver without oxmysql, console command orvexj9'

-- No `dependencies { 'orvexorm' }` on purpose: with it, `stop orvexorm` stops this resource
-- first (spike S1) and `orvexj9 hang` could not show DRIVER_UNRESPONSIVE. server.cfg must
-- `ensure orvexorm` before this resource.

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
    'runtime.lua',
}
