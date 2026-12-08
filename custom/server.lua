-- Edit this file to hook blue_loans into your own systems. Updates to blue_loans leave it as the place to merge.
Custom = {}

---May this player work the loan desk for this lender (see applications and loans, make offers, decline)?
---`default` is blue_loans' own answer: their job is the lender's account and their grade is a boss grade (or
---bankAuth on Qbox), or at least the lender's lowest approving grade set in /loansadmin.
---@param src number
---@param lender string Renewed-Banking account id, the job name
---@param default boolean
---@param desk boolean true when the player opens the desk or acts on it: check where they are here. False for notices and the teller's Loan desk option.
---@return boolean
function Custom.canManage(src, lender, default, desk)
    return default
end

---May this player use /loansadmin?
function Custom.isAdmin(src)
    return IsPlayerAceAllowed(tostring(src), 'blue_loans.admin')
end

---Tells an online player something. Change it to use your phone or notify resource.
---@param kind 'inform'|'success'|'error'
function Custom.notify(src, title, text, kind)
    TriggerClientEvent('ox_lib:notify', src, { title = title, description = text, type = kind or 'inform' })
end

---Called after every change to a loan, with what happened: 'applied', 'offered', 'declined', 'cancelled', 'started',
---'payment', 'missed', 'defaulted', 'paid_off', 'cleared', 'expired'. Use it to log to Discord or your business log.
---The same thing is fired as the server event 'blue_loans:<what>' (loan, amount).
function Custom.onLoan(what, loan, amount, src)
end
