-- tests/fivem/rollback-1.3.0/fxmanifest.lua
-- Trial of the 2.0 -> 1.3.0 rollback (ARGUS A-21, guide « Migrer vers la 2.0 », section 12).
-- luacheck: read globals fx_version game server_only name lua54 server_scripts

fx_version 'cerulean'
game 'common'
server_only 'yes'
lua54 'yes'
name 'orvex-rollback-trial'
server_scripts { '@orvexorm/lib/import.lua', 'trial.lua' }
