fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'blue_loans'
author 'JustBlueDolphin'
description 'Player-run loans and credit scores for Renewed-Banking: lenders lend from their business account'
version '0.1.0'

shared_scripts {
    '@ox_lib/init.lua',
    'config.lua',
    'shared/rules.lua',
}

client_script 'client/main.lua'

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'bridge/server.lua',
    'custom/server.lua',
    'server/main.lua',
}

ui_page 'web/index.html'

files {
    'web/index.html',
    'web/style.css',
    'web/app.js',
}

-- All of these run on clients too. oxmysql is loaded through @oxmysql above and is not listed: a resource that only
-- the server runs must never be a dependency of one with client scripts, or players are dropped on join.
dependencies {
    'ox_lib',
    'ox_target',
    'Renewed-Banking',
}
