-- tests/fivem/j4-bench/fxmanifest.lua
-- J4 acceptance: the ORM workload through the bundled driver versus oxmysql (console command
-- orvexbench). Test only; needs oxmysql and orvexorm started before it.
-- luacheck: read globals fx_version game server_only name description lua54 dependencies server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j4-bench'
description 'OrvexORM J4 acceptance: bundled driver versus oxmysql, console command orvexbench'

dependencies { 'oxmysql', 'orvexorm' }

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    '@orvexorm/lib/import.lua',
    'bench.lua',
}
