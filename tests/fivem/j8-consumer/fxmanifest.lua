-- tests/fivem/j8-consumer/fxmanifest.lua
-- J8 check (docs/plan-2.0.md): migrations, Model.sync and ORM.introspect through import.lua in a real
-- FXServer, against the database of orvex_connection_string. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j8-consumer'
description 'OrvexORM J8 check: migrations, Model.sync and introspection, console command orvexj8'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
