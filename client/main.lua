-- Teller targets, the loans screen and /loansadmin. Every action is checked again on the server.
-- Screen action -> server callback. Only these may be called from the page.
local CALLS <const> = {
    borrower = 'borrower', desk = 'desk', apply = 'apply', cancel = 'cancel', accept = 'accept', pay = 'pay', offer = 'offer',
    refuse = 'refuse', admin = 'admin', adminSave = 'admin:save', adminRemove = 'admin:remove',
}

local function open(view)
    local data = lib.callback.await('blue_loans:' .. view, false)
    if not data then
        local text = view == 'desk' and 'You do not work a loan desk' or view == 'admin' and 'Admins only' or 'The bank is not answering'
        return lib.notify({ title = 'Loans', description = text, type = 'error' })
    end
    SetNuiFocus(true, true)
    SendNUIMessage({ action = 'open', view = view, data = data })
end

RegisterNUICallback('call', function(body, cb)
    if type(body) ~= 'table' or not CALLS[body.name] then return cb(false) end
    cb(lib.callback.await('blue_loans:' .. CALLS[body.name], false, body.data) or false)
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

-- /loansadmin opens the admin view of the same screen.
RegisterCommand('loansadmin', function() open('admin') end, false)
