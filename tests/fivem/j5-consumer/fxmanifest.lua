-- tests/fivem/j5-consumer/fxmanifest.lua
-- J5 acceptance check (docs/plan-2.0.md): a consumer that includes OrvexORM through
-- import.lua and drives the bundled driver on PostgreSQL (postgres:// connection string). Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j5-consumer'
description 'OrvexORM J5 acceptance: bundled driver on PostgreSQL through import.lua, console command orvexj5'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
