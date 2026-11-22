-- tests/fivem/big-bench/fxmanifest.lua
-- A-18 guard: console command orvexbig <n>... reads n narrow rows and prints the call time,
-- the longest server tick during it and the Lua memory. Test only.
-- luacheck: read globals fx_version game server_only name lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'
name 'orvex-big-bench'
server_scripts { '@orvexorm/lib/import.lua', 'bench.lua' }
