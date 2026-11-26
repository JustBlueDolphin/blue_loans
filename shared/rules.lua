-- Pure loan maths: terms, credit score, the payment schedule and payments. No FiveM calls, so tests/rules_test.lua
-- can run it outside the game. Every amount is a whole number of dollars.
Rules = {}

---Total owed and the size of each payment for a flat-rate loan: $10,000 at 10% over 10 payments is $11,000, $1,100 each.
---@return integer total, integer installment
function Rules.terms(principal, rate, payments)
    local total = principal + math.ceil(principal * rate / 100)
    return total, math.ceil(total / payments)
end

---@param stats { onTime: integer, paidOff: integer, missed: integer, defaults: integer }
function Rules.score(stats, cfg)
    local score = cfg.start
        + (stats.onTime or 0) * cfg.onTime
        + (stats.paidOff or 0) * cfg.paidOff
        + (stats.missed or 0) * cfg.missed
        + (stats.defaults or 0) * cfg.default
    return math.max(cfg.min, math.min(cfg.max, score))
end

---@param bands { [1]: integer, [2]: string }[] upper bounds (exclusive), lowest first
function Rules.band(score, bands)
    for _, band in ipairs(bands) do
        if score < band[1] then return band[2] end
    end
    return bands[#bands][2]
end

function Rules.remaining(loan)
    return loan.total - loan.paid
end

local function event(list, kind, amount)
    list[#list + 1] = { kind = kind, amount = amount or 0 }
end

---Advances an active or defaulted loan by `dt` seconds at time `now`: payments that came due join `overdue`, and
---every `grace` seconds the borrower spends online while overdue is a missed payment with a late fee. Misses only
---count online, so time away from the server never counts against anyone.
---@return { kind: string, amount: integer }[] events 'missed', 'default'
function Rules.tick(loan, now, dt, online, cfg)
    local events = {}
    if loan.status == 'active' then
        while now >= loan.next_due and Rules.remaining(loan) - loan.overdue > 0 do
            loan.overdue = loan.overdue + math.min(loan.installment, Rules.remaining(loan) - loan.overdue)
            loan.next_due = loan.next_due + loan.interval
        end
    end
    -- Misses only count while the loan is active: in default everything is already due, with no more fees.
    if loan.status == 'active' and loan.overdue > 0 and online then
        loan.late = loan.late + dt
        if loan.late >= cfg.grace then
            loan.late = 0
            loan.missed = loan.missed + 1
            loan.stretch = loan.stretch + 1
            local fee = math.max(1, math.ceil(loan.installment * cfg.lateFeePercent / 100))
            loan.total = loan.total + fee
            loan.overdue = loan.overdue + fee
            event(events, 'missed', fee)
            if loan.missed >= cfg.defaultAfter then
                loan.status = 'defaulted'
                loan.defaulted = 1
                event(events, 'default', Rules.remaining(loan))
            end
        end
    end
    -- In default the whole balance is due, and any money that reaches the borrower's bank goes to it.
    if loan.status == 'defaulted' then loan.overdue = Rules.remaining(loan) end
    return events
end

---Applies a payment that has already been taken from the borrower. Overdue money is paid first.
---@return { kind: string, amount: integer }[] events 'on_time', 'late', 'paid_off', 'cleared'
function Rules.pay(loan, amount)
    local events = {}
    local wasOverdue = loan.overdue > 0
    loan.paid = loan.paid + amount
    loan.overdue = math.max(0, loan.overdue - amount)
    if wasOverdue and loan.overdue == 0 then
        event(events, loan.stretch == 0 and 'on_time' or 'late', amount)
        loan.stretch, loan.late = 0, 0
    end
    if Rules.remaining(loan) <= 0 then
        loan.overdue = 0
        -- Paying off a loan that defaulted clears the debt but earns no credit for it.
        event(events, loan.defaulted == 1 and 'cleared' or 'paid_off', loan.paid)
        loan.status = 'paid'
    end
    return events
end

return Rules
