-- tests/fivem/j10-consumer/fxmanifest.lua
-- J10 check (docs/plan-2.0.md, spike S5): interactive transactions through import.lua and
-- the default adapter, against the database of orvex_connection_string. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j10-consumer'
description 'OrvexORM J10 check: ORM.interactive, console commands orvexj10 and orvexj10 hold|holdsleep'

-- server.cfg must `ensure orvexorm` before this resource (no dependencies, as in J9).

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
