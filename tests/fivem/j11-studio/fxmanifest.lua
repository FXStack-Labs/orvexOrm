-- tests/fivem/j11-studio/fxmanifest.lua
-- J11 check (docs/plan-2.0.md): `orvexj11` creates the fixture tables the Studio HTTP API is
-- then checked against (studio-check.js), on the database of orvex_connection_string.
-- Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j11-studio'
description 'OrvexORM J11 check: Studio fixture tables, console command orvexj11'

server_scripts {
    '@orvexorm/lib/import.lua',
    'fixtures.lua',
}
