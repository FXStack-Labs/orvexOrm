-- tests/fivem/spike-probe/fxmanifest.lua
-- Spike S1 (docs/plan-2.0.md, J0): Lua probe calling the orvex-spike exports.
-- Test resource only, never loaded by orvexorm. See tests/fivem/CHECKLIST.md.
-- luacheck: read globals fx_version game server_only name description lua54 dependency server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-spike-probe'
description 'OrvexORM spike S1: Lua probe, console command orvexspike'

dependency 'orvex-spike'

server_scripts {
    'report.lua',
    'cases.lua',
    'probe.lua',
}
