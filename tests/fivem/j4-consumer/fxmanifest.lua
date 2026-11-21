-- tests/fivem/j4-consumer/fxmanifest.lua
-- J4 acceptance check (docs/plan-2.0.md): a consumer that includes OrvexORM through
-- import.lua and drives the bundled driver (pool, batch, typed errors, models). Test only.
-- luacheck: read globals fx_version game server_only name description lua54 dependency server_scripts node_version

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j4-consumer'
description 'OrvexORM J4 acceptance: bundled driver through import.lua, console commands orvexj4 and orvexlag'

-- No `dependency 'orvexorm'` on purpose: with it, `stop orvexorm` stops this resource first
-- (spike S1), and `orvexj4 hang` could not show DRIVER_UNRESPONSIVE. server.cfg must
-- `ensure orvexorm` before this resource.

node_version '22'

server_scripts {
    '@orvexorm/lib/import.lua',
    'boot.lua',
    'consumer.lua',
    'lag.js',
}
