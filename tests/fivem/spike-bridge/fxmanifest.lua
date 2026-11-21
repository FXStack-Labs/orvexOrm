-- tests/fivem/spike-bridge/fxmanifest.lua
-- Spike S1 (docs/plan-2.0.md, J0): JS side of the Lua ↔ JS bridge. Test resource only,
-- never loaded by orvexorm. See tests/fivem/CHECKLIST.md.
-- luacheck: read globals fx_version game server_only name description node_version dependencies server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'

name 'orvex-spike'
description 'OrvexORM spike S1: JS exports for the Lua <-> JS bridge matrix'
node_version '22'

dependencies {
    '/server:12913',
}

server_scripts {
    'values.js',
    'server.js',
}
