-- tests/fivem/j10-spoof/fxmanifest.lua
-- J10 review check: a resource that raises onResourceStop itself (TriggerEvent) for a
-- consumer and for orvexorm must change nothing. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j10-spoof'
description 'OrvexORM J10 check: spoofed onResourceStop, console command orvexj10spoof'

server_scripts {
    'spoof.lua',
}
