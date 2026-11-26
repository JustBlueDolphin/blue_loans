-- Run from the resource folder: lua tests/rules_test.lua  (or lupa: see README, Tests)
dofile('shared/rules.lua')

local cfg = { start = 600, min = 300, max = 850, onTime = 5, paidOff = 20, missed = -30, default = -120,
    grace = 100, lateFeePercent = 5, defaultAfter = 3 }

local total, each = Rules.terms(10000, 10, 10)
assert(total == 11000 and each == 1100, 'terms')
total, each = Rules.terms(1000, 0, 3)
assert(total == 1000 and each == 334, 'rounded up installment')

assert(Rules.score({}, cfg) == 600, 'new borrower')
assert(Rules.score({ defaults = 5 }, cfg) == 300, 'floor')
assert(Rules.score({ onTime = 100 }, cfg) == 850, 'ceiling')
local bands = { { 580, 'Poor' }, { 670, 'Fair' }, { 740, 'Good' }, { 800, 'Very good' }, { 851, 'Excellent' } }
assert(Rules.band(300, bands) == 'Poor' and Rules.band(600, bands) == 'Fair' and Rules.band(850, bands) == 'Excellent', 'bands')

local function loan()
    return { status = 'active', total = 3000, paid = 0, installment = 1000, interval = 50, next_due = 50,
        overdue = 0, late = 0, missed = 0, stretch = 0, defaulted = 0 }
end

-- Paid as each payment comes due: three on-time events, then paid off.
local l, kinds = loan(), {}
for now = 50, 150, 50 do
    assert(#Rules.tick(l, now, 50, true, cfg) == 0)
    assert(l.overdue == 1000, 'one payment due at ' .. now)
    for _, e in ipairs(Rules.pay(l, 1000)) do kinds[#kinds + 1] = e.kind end
end
assert(table.concat(kinds, ',') == 'on_time,on_time,on_time,paid_off', table.concat(kinds, ','))
assert(l.status == 'paid' and l.overdue == 0)

-- Offline time never counts as missed, but payments still come due.
l = loan()
Rules.tick(l, 120, 1000, false, cfg)
assert(l.overdue == 2000 and l.missed == 0 and l.late == 0, 'offline')

-- Never paying: a miss and fee per grace period online, default on the third.
l = loan()
local events = {}
for now = 60, 400, 60 do
    for _, e in ipairs(Rules.tick(l, now, 60, true, cfg)) do events[#events + 1] = e.kind end
end
assert(table.concat(events, ',') == 'missed,missed,missed,default', table.concat(events, ','))
assert(l.status == 'defaulted' and l.total == 3150 and l.overdue == 3150, 'fees added, all due in default')
assert(#Rules.tick(l, 1000, 500, true, cfg) == 0 and l.total == 3150, 'no more fees or misses once defaulted')

-- Paying a defaulted loan off clears it without the paid-off bonus.
events = Rules.pay(l, 3150)
assert(events[#events].kind == 'cleared' and l.status == 'paid')

-- A late payment after a miss counts as late, not on time; paying early ends the loan sooner.
l = loan()
Rules.tick(l, 50, 0, true, cfg)
Rules.tick(l, 50, 100, true, cfg) -- one miss: overdue 1000 + 50 fee
assert(l.missed == 1 and l.overdue == 1050)
assert(Rules.pay(l, 1050)[1].kind == 'late')
assert(#Rules.pay(l, 500) == 0 and l.overdue == 0, 'extra payment is not an event')
Rules.tick(l, 100, 0, true, cfg)
assert(l.overdue == 1000, 'next installment due')
Rules.pay(l, 1000)
Rules.tick(l, 150, 0, true, cfg)
assert(l.overdue == 500, 'last installment is only what is left')

print('rules_test: all passed')
