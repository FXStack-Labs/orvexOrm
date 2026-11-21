-- tests/fivem/j6-consumer/fxmanifest.lua
-- J6 check (docs/plan-2.0.md): the dialect layer loaded through import.lua in a real
-- FXServer, its SQL run against the database of orvex_connection_string. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j6-consumer'
description 'OrvexORM J6 check: dialect DDL, upsert, case-insensitive search and introspection, console command orvexj6'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
