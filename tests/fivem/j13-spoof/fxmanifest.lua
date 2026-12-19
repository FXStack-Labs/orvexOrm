-- tests/fivem/j13-spoof/fxmanifest.lua
-- J13 review check: a resource other than txAdmin's `monitor` that raises
-- txAdmin:events:serverShuttingDown must not run the ORM.onShutdown callbacks. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j13-spoof'
description 'OrvexORM J13 check: spoofed txAdmin shutdown, console command orvexj13spoof'

server_scripts {
    'spoof.lua',
}
