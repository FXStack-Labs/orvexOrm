-- tests/fivem/j7-consumer/fxmanifest.lua
-- J7 check (docs/plan-2.0.md): models, builder, relations and transactions through import.lua in a real
-- FXServer, against the database of orvex_connection_string. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j7-consumer'
description 'OrvexORM J7 check: the ORM on the dialect of the server, console command orvexj7'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
