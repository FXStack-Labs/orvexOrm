-- tests/fivem/audit-consumer/fxmanifest.lua
-- Check of the behaviours fixed by the consolidation audit of December 2026, seen from a
-- consumer resource on a real FXServer (tests/fivem/CHECKLIST.md, section 13). Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-audit-consumer'
description 'OrvexORM check of the consolidation audit fixes, console command orvexaudit'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
