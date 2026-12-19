-- tests/fivem/j13-consumer/fxmanifest.lua
-- J13 check: the 2.1 additions seen from a consumer resource on a real FXServer (raw helpers,
-- builder additions, stats and ping, error event, slow query split, debug convar, retries,
-- onShutdown). Test only.
-- luacheck: read globals fx_version game server_only name description lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'

name 'orvex-j13-consumer'
description 'OrvexORM J13 check: 2.1 additions, console command orvexj13'

server_scripts {
    '@orvexorm/lib/import.lua',
    'consumer.lua',
}
