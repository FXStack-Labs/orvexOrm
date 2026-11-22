-- tests/fivem/j10-observer/fxmanifest.lua
-- J10 check: watches the row orvex-j10-consumer locks, and measures how long after the stop
-- of that resource the lock is free. Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j10-observer'
description 'OrvexORM J10 check: lock release after a consumer stops, console command orvexj10watch'

server_scripts {
    '@orvexorm/lib/import.lua',
    'observer.lua',
}
