fx_version 'cerulean'
game 'gta5'
lua54 'yes'
name 'vanta-banking'
author 'Vanta Core'
description 'Banking for Vanta Core: accounts, cards and ATMs, business accounts, savings, invoices and fines, loans and credit'
version '2.0.0'
repository 'https://github.com/Vanta-Core-FiveM/vanta-banking'

-- Lets resources that use exports['qb-banking'] (society money, paychecks, bills) work with this one.
provide 'qb-banking'

shared_scripts {
    '@vanta-core/shared/locale.lua',
    'locales/en.lua',
    'config.lua',
}

client_scripts {
    'lib/zones.lua',
    'client.lua',
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/main.lua', -- first: the Bank helpers the others use
    'server/accounts.lua',
    'server/cards.lua',
    'server/invoices.lua',
    'server/loans.lua',
    'server/ui.lua',
    'server/compat.lua',
}

ui_page 'html/index.html'

files {
    'html/index.html',
    'html/vanta.css',
    'html/bank.css',
    'html/icons.js',
    'html/app.js',
}

dependencies {
    'vanta-core',
    'oxmysql',
}
