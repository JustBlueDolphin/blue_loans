-- Run from the resource folder: lua tests/server_test.lua  (or lupa: see README, Tests)
-- Moves money through the real server script, on a small fake server with its own clock, banks and database.
local HOUR <const>, DAY <const> = 3600, 86400
local START <const> = 1000000 -- os.time() when the fake server starts

---A loan as the database holds it.
local function loan(id, values)
    local row = { id = id, identifier = 'ANN', borrower = 'Ann Test', lender = 'bank', status = 'active', requested = 1000,
        requested_payments = 2, reason = '', purpose = 'personal', principal = 1000, rate = 0, total = 1000, paid = 0,
        payments = 2, installment = 500, interval = DAY, next_due = START + DAY, overdue = 0, late = 0, missed = 0,
        stretch = 0, defaulted = 0, banker = '', banker_name = '', created_at = START, updated_at = START, expires_at = 0 }
    for key, value in pairs(values or {}) do row[key] = value end
    return row
end

local function offer(id)
    return loan(id, { status = 'offered', next_due = 0, expires_at = START + DAY })
end

---Starts the resource with these open loans. The bank holds $10,000, Ann $2,000 and Bob $2,000. Ann is on server id 1.
local function start(rows)
    local s = { clock = 0, account = 10000, money = { ANN = 2000, BOB = 2000 }, online = 'ANN', refuses = false,
        stored = {}, events = {}, statement = {}, fired = {}, notices = {} }
    function s.database() end -- runs before each save is stored: may wait, or raise an error

    -- Threads and time.
    local timers = {}
    local function resume(thread, ...)
        local ok, err = coroutine.resume(thread, ...)
        if not ok then error(debug.traceback(thread, tostring(err)), 0) end
    end
    local function after(ms, fn) timers[#timers + 1] = { at = s.clock + ms, fn = fn } end
    local function thread(fn) resume(coroutine.create(fn)) end
    function s.wait(ms)
        local me = coroutine.running()
        after(ms, function() resume(me) end)
        coroutine.yield()
    end
    function s.run(ms)
        local stop = s.clock + ms
        while true do
            local first
            for i, timer in ipairs(timers) do
                if timer.at <= stop and (not first or timer.at < timers[first].at) then first = i end
            end
            if not first then break end
            local timer = table.remove(timers, first)
            s.clock = math.max(s.clock, timer.at)
            timer.fn()
        end
        s.clock = stop
    end

    -- The database.
    local function prepare(sql, values)
        if not sql:find('UPDATE blue_loans SET', 1, true) then return 1 end
        local row, i = {}, 0
        for field in sql:gmatch('`([%w_]+)` = %?') do
            i = i + 1
            row[field] = values[i]
        end
        s.database(row)
        s.stored[values[#values]] = row
        return 1
    end
    local MySQL = {
        transaction = { await = function() return true end },
        scalar = { await = function() return 1 end },
        query = { await = function(sql)
            if sql:find('CREATE INDEX', 1, true) then error('MySQL has no CREATE INDEX IF NOT EXISTS') end
            if sql:find('FROM blue_loans_lenders', 1, true) then
                return { { account = 'bank', label = 'Bank', max_amount = 50000, max_rate = 25, max_payments = 30,
                    min_score = 0, min_grade = -1, purposes = '', enabled = 1 } }
            end
            return sql:find("status IN ('applied'", 1, true) and rows or {}
        end },
        insert = setmetatable({ await = function() return 99 end }, { __call = function(_, _, values)
            s.events[#s.events + 1] = values[3]
        end }),
        prepare = setmetatable({ await = prepare }, { __call = function(_, sql, values)
            thread(function() pcall(prepare, sql, values) end)
        end }),
    }

    -- Renewed-Banking and Qbox.
    local function change(_, _, amount)
        if s.refuses or s.account + amount < 0 then return false end
        s.account = s.account + amount
        return true
    end
    local function player()
        local id = s.online
        return id and {
            PlayerData = { source = 1, citizenid = id, charinfo = { firstname = id, lastname = 'Test' }, money = { bank = s.money[id] },
                job = { name = 'none', grade = { level = 0 } } },
            Functions = {
                AddMoney = function(_, amount) s.money[id] = s.money[id] + amount return true end,
                RemoveMoney = function(_, amount) s.money[id] = s.money[id] - amount return true end,
            },
        }
    end
    local callbacks, handlers, exported = {}, {}, {}
    local env = setmetatable({
        MySQL = MySQL,
        os = { time = function() return START + s.clock // 1000 end },
        print = function() end,
        lib = { callback = { register = function(name, fn) callbacks[name] = fn end } },
        exports = setmetatable({
            ['Renewed-Banking'] = {
                getAccountMoney = function() return s.account end,
                addAccountMoney = change,
                removeAccountMoney = function(self, account, amount) return change(self, account, -amount) end,
                handleTransaction = function(_, _, _, amount, _, _, _, kind)
                    s.statement[#s.statement + 1] = kind == 'deposit' and amount or -amount
                end,
            },
            qbx_core = {
                GetPlayer = player,
                GetPlayerByCitizenId = function(_, id) return id == s.online and player() or nil end,
            },
        }, { __call = function(_, name, fn) exported[name] = fn end }),
        GetResourceState = function() return 'started' end,
        GetPlayers = function() return s.online and { '1' } or {} end,
        GetPlayerName = function() return 'Player' end,
        Player = function() return { state = { set = function() end } } end,
        TriggerClientEvent = function(_, _, notice) s.notices[#s.notices + 1] = notice.description end,
        TriggerEvent = function(name) s.fired[#s.fired + 1] = name:gsub('^blue_loans:', '') end,
        AddEventHandler = function(name, fn) handlers[name] = fn end,
        CreateThread = function(fn) after(0, function() thread(fn) end) end,
        SetTimeout = function(ms, fn) after(ms, function() thread(fn) end) end,
        Wait = s.wait,
        promise = { new = function()
            return { resolve = function(self, value)
                self.done, self.value = true, value
                if self.waiting then resume(self.waiting) end
            end }
        end },
        Citizen = {
            CreateThreadNow = thread,
            Await = function(p)
                if not p.done then
                    p.waiting = coroutine.running()
                    coroutine.yield()
                end
                return p.value
            end,
        },
    }, { __index = _G })
    env._G = env
    for _, file in ipairs({ 'config.lua', 'shared/rules.lua', 'bridge/server.lua', 'custom/server.lua', 'server/main.lua' }) do
        assert(loadfile(file, 't', env))()
    end
    s.custom, s.config, s.exported = env.Custom, env.Config, exported

    ---Ann's click on the loans screen. The answer is in the returned table once it is there.
    function s.click(action, data)
        local click = {}
        thread(function() click.answer = callbacks['blue_loans:' .. action](1, data) end)
        return click
    end
    function s.event(name, ...)
        if handlers[name] then handlers[name](...) end
    end
    return s
end

local checks, failed = 0, 0
local function check(name, test)
    checks = checks + 1
    local ok, err = xpcall(test, debug.traceback)
    if ok then return end
    failed = failed + 1
    print(('FAILED: %s\n  %s'):format(name, err))
end

local function same(what, got, expected)
    if got ~= expected then error(('%s is %s, expected %s'):format(what, tostring(got), tostring(expected)), 2) end
end

local function refuse() error('the database is away') end
local function silent() coroutine.yield() end

---Where the money is: the bank's account, Ann, Bob. Nothing here may create or lose any.
local function money(s, account, ann, bob)
    same("the bank's account", s.account, account)
    same("Ann's money", s.money.ANN, ann)
    same("Bob's money", s.money.BOB, bob or 2000)
end

check('an accepted offer is paid out, saved and on the statement', function()
    local s = start({ offer(1) })
    local click = s.click('accept', { id = 1 })
    s.run(100)
    same('ok', click.answer.ok, true)
    money(s, 9000, 3000)
    same('saved status', s.stored[1].status, 'active')
    same('statement', table.concat(s.statement, ' '), '-1000')
    same('events', table.concat(s.events, ' '), 'start')
end)

check('the statement line is there before the save is answered', function()
    local s = start({ offer(1) })
    s.database = silent
    s.click('accept', { id = 1 })
    money(s, 9000, 3000)
    same('statement', table.concat(s.statement, ' '), '-1000')
end)

check('a payout the database refuses is undone on both sides, and on the statement', function()
    local s = start({ offer(1) })
    s.database = refuse
    local click = s.click('accept', { id = 1 })
    s.run(100)
    same('ok', click.answer.ok, false)
    money(s, 10000, 2000)
    same('statement', table.concat(s.statement, ' '), '-1000 1000')
    s.database = function() end
    s.run(6000)
    same('saved status', s.stored[1].status, 'offered')
end)

check('a database that never answers does not hold the player forever', function()
    local s = start({ offer(1), loan(2) })
    s.database = silent
    local click = s.click('accept', { id = 1 })
    s.run(11000)
    same('answered', click.answer ~= nil, true)
    money(s, 10000, 2000)
    s.database = function() end
    click = s.click('pay', { id = 2, amount = 100 })
    s.run(100)
    same('next request', click.answer.ok, true)
end)

check('an undo never takes the money from the next character on that server id', function()
    local s = start({ offer(1) })
    s.database = silent
    local click = s.click('accept', { id = 1 })
    s.online = 'BOB'
    s.run(11000)
    money(s, 9000, 3000)
    same('ok', click.answer.ok, false)
    s.database = function() end
    s.run(20000)
    same('saved status', s.stored[1].status, 'active') -- paid out, so still owed
end)

check('a payout already spent stays a loan', function()
    local s = start({ offer(1) })
    s.database = function()
        s.money.ANN = 10
        refuse()
    end
    local click = s.click('accept', { id = 1 })
    s.run(100)
    same('ok', click.answer.ok, false)
    money(s, 9000, 10)
    s.database = function() end
    s.run(6000)
    same('saved status', s.stored[1].status, 'active')
end)

check('a payment the lender cannot take goes back to the borrower', function()
    local s = start({ loan(1) })
    s.refuses = true
    local click = s.click('pay', { id = 1, amount = 300 })
    s.run(100)
    same('ok', click.answer.ok, false)
    money(s, 10000, 2000)
    same('paid', s.exported.GetLoan(1).paid, 0)
    same('events', #s.events, 0)
end)

check('a failing notice or hook never leaves a payment unsaved', function()
    local s = start({ loan(1) })
    s.custom.notify = function() error('the phone is off') end
    s.custom.onLoan = function() error('no log') end
    local click = s.click('pay', { id = 1, amount = 1000 })
    s.run(100)
    same('ok', click.answer.ok, true)
    money(s, 11000, 1000)
    same('saved status', s.stored[1].status, 'paid')
    same('saved paid', s.stored[1].paid, 1000)
end)

check('the newest state is stored last, also when the first save is slow', function()
    local s = start({ loan(1) })
    local saves = 0
    s.database = function()
        saves = saves + 1
        if saves == 1 then s.wait(500) end
    end
    s.click('pay', { id = 1, amount = 100 })
    s.run(10)
    s.click('pay', { id = 1, amount = 200 })
    s.run(2000)
    same('saved paid', s.stored[1].paid, 300)
end)

check('a payment the database refuses is saved as soon as it is back', function()
    local s = start({ loan(1) })
    s.database = refuse
    s.click('pay', { id = 1, amount = 100 })
    s.run(7000)
    same('saved', s.stored[1], nil)
    s.database = function() end
    s.run(6000)
    same('saved paid', s.stored[1].paid, 100)
end)

check('a due payment is taken by itself and saved', function()
    local s = start({ loan(1, { next_due = START + 30 }) })
    s.run(61000)
    money(s, 10500, 1500)
    same('saved paid', s.stored[1].paid, 500)
    same('saved overdue', s.stored[1].overdue, 0)
    same('saved next payment', s.stored[1].next_due, START + 30 + DAY)
    same('events', table.concat(s.events, ' '), 'payment on_time')
end)

check('a missed payment is saved when the notice about it fails', function()
    local s = start({ loan(1, { next_due = START - 1, late = 24 * HOUR - 60, overdue = 0 }) })
    s.money.ANN = 0
    s.custom.notify = function() error('the phone is off') end
    s.run(61000)
    same('saved missed', s.stored[1] and s.stored[1].missed, 1)
    same('saved total', s.stored[1].total, 1025)
    money(s, 10000, 0)
end)

check("a deleted character's loans are closed, so the lender can be removed", function()
    local s = start({ loan(1), loan(2, { identifier = 'BOB' }) })
    s.event('qbx_core:server:characterDeleted', 'ANN')
    s.run(100)
    same('saved status', s.stored[1] and s.stored[1].status, 'cancelled')
    same("Bob's loan", s.exported.GetLoan(2).status, 'active')
    same('lender with an open loan', s.exported.RemoveLender('bank').ok, false)
    s.event('qbx_core:server:characterDeleted', 'BOB')
    same('lender without', s.exported.RemoveLender('bank').ok, true)
end)

print(('%d checks, %d failed'):format(checks, failed))
assert(failed == 0, 'server tests failed')
