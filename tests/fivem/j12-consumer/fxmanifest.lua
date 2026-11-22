-- tests/fivem/j12-consumer/fxmanifest.lua
-- J12 check (docs/plan-2.0.md): the hardening seen from a consumer resource on a real
-- FXServer: slow query log, complete stats(), no server text or param in the logs. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j12-consumer'
description 'OrvexORM J12 check: slow query log, stats and log hygiene, console command orvexj12'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
