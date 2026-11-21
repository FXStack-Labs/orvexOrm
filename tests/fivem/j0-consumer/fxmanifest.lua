-- tests/fivem/j0-consumer/fxmanifest.lua
-- J0 acceptance check (docs/plan-2.0.md): a consumer that includes OrvexORM the recommended
-- way and calls exports.orvexorm:ping() from a thread. Test resource only.
-- luacheck: read globals fx_version game server_only name description lua54 dependency server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j0-consumer'
description 'OrvexORM J0 acceptance: import.lua consumer, console command orvexj0'

dependency 'orvexorm'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
