-- Teller targets, the loans screen and /loansadmin. Every action is checked again on the server.
local CALLS <const> = { borrower = true, desk = true, apply = true, cancel = true, accept = true, pay = true, offer = true, refuse = true }

local function open(view)
    local data = lib.callback.await('blue_loans:' .. view, false)
    if not data then
        return lib.notify({ title = 'Loans', description = view == 'desk' and 'You do not work a loan desk' or 'The bank is not answering', type = 'error' })
    end
    SetNuiFocus(true, true)
    SendNUIMessage({ action = 'open', view = view, data = data })
end

RegisterNUICallback('call', function(body, cb)
    if type(body) ~= 'table' or not CALLS[body.name] then return cb(false) end
    cb(lib.callback.await('blue_loans:' .. body.name, false, body.data) or false)
end)

RegisterNUICallback('close', function(_, cb)
    SetNuiFocus(false, false)
    cb(true)
end)

exports.ox_target:addModel(Config.tellerModels, {
    {
        name = 'blue_loans_open',
        icon = 'fas fa-hand-holding-dollar',
        label = 'Loans',
        distance = Config.targetDistance,
        onSelect = function() open('borrower') end,
    },
    {
        name = 'blue_loans_desk',
        icon = 'fas fa-briefcase',
        label = 'Loan desk',
        distance = Config.targetDistance,
        canInteract = function() return LocalPlayer.state.loanDesk == true end,
        onSelect = function() open('desk') end,
    },
})

AddEventHandler('onResourceStop', function(resource)
    if resource ~= cache.resource then return end
    exports.ox_target:removeModel(Config.tellerModels, { 'blue_loans_open', 'blue_loans_desk' })
    SetNuiFocus(false, false)
end)

exports('OpenLoans', function() open('borrower') end)
exports('OpenDesk', function() open('desk') end)

-- /loansadmin ---------------------------------------------------------------------------------------------------

local function result(response, success)
    if response and response.ok then
        if success then lib.notify({ title = 'Loans', description = success, type = 'success' }) end
        return true
    end
    lib.notify({ title = 'Loans', description = response and response.error or 'That did not work', type = 'error' })
end

local openAdmin

local function edit(lender)
    local input = lib.inputDialog(lender and ('Edit ' .. lender.label) or 'New lender', {
        { type = 'input', label = 'Account (job name)', description = 'The Renewed-Banking business account loans are paid from', required = true, default = lender and lender.account, disabled = lender ~= nil },
        { type = 'input', label = 'Name players see', required = true, default = lender and lender.label },
        { type = 'number', label = 'Largest loan', required = true, min = 1, default = lender and lender.max_amount or 50000 },
        { type = 'number', label = 'Highest interest %', required = true, min = 0, max = 1000, default = lender and lender.max_rate or 25 },
        { type = 'number', label = 'Most payments', required = true, min = 1, max = 1000, default = lender and lender.max_payments or 30 },
        { type = 'number', label = 'Lowest credit score', description = '0 lends to anyone', min = 0, max = Config.score.max, default = lender and lender.min_score or 0 },
        { type = 'number', label = 'Lowest grade that runs the desk', description = 'Empty: boss grades only', min = 0, max = 100, default = lender and lender.min_grade >= 0 and lender.min_grade or nil },
        { type = 'checkbox', label = 'Taking applications', checked = not lender or lender.enabled },
    })
    if not input then return openAdmin() end
    local response = lib.callback.await('blue_loans:admin:save', false, {
        account = lender and lender.account or input[1], label = input[2], max_amount = input[3], max_rate = input[4],
        max_payments = input[5], min_score = input[6] or 0, min_grade = input[7], enabled = input[8],
    })
    result(response, 'Lender saved')
    openAdmin()
end

local function manage(lender)
    lib.registerContext({
        id = 'blue_loans_lender',
        title = lender.label,
        menu = 'blue_loans_admin',
        options = {
            { title = 'Edit limits', icon = 'pen', onSelect = function() edit(lender) end },
            {
                title = 'Remove lender', icon = 'trash', iconColor = '#e05252',
                description = 'Only when it has no open loans. Turn off "Taking applications" to stop new ones',
                onSelect = function()
                    if lib.alertDialog({ header = 'Remove ' .. lender.label .. '?', content = 'Its account and money stay in Renewed-Banking.', centered = true, cancel = true }) == 'confirm' then
                        result(lib.callback.await('blue_loans:admin:remove', false, lender.account), 'Lender removed')
                    end
                    openAdmin()
                end,
            },
        },
    })
    lib.showContext('blue_loans_lender')
end

function openAdmin()
    local list = lib.callback.await('blue_loans:admin:list', false)
    if not list then return lib.notify({ title = 'Loans', description = 'Admins only', type = 'error' }) end
    local options = { { title = 'Add a lender', description = 'A business account that gives out loans', icon = 'plus', onSelect = function() edit() end } }
    for _, lender in ipairs(list) do
        options[#options + 1] = {
            title = lender.label,
            description = ('%s · %s · up to %s%s'):format(lender.account, lender.balance and (Config.currency .. lender.balance) or 'no account',
                Config.currency .. lender.max_amount, lender.enabled and '' or ' · off'),
            icon = 'building-columns',
            arrow = true,
            onSelect = function() manage(lender) end,
        }
    end
    lib.registerContext({ id = 'blue_loans_admin', title = 'Lenders', options = options })
    lib.showContext('blue_loans_admin')
end

RegisterCommand('loansadmin', function() openAdmin() end, false)
