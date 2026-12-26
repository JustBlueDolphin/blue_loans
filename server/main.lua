-- Loans and credit scores on top of Renewed-Banking. A lender is a Renewed-Banking business account: every loan is
-- paid out of it and every payment goes back into it. Open loans live in memory and are written through to the
-- database; closed ones only in the database.
local RENEWED <const> = 'Renewed-Banking'
local OPEN <const> = { applied = true, offered = true, active = true, defaulted = true }
local CLOSED_LIST <const> = "'paid','declined','cancelled','expired'"

local lenders = {} ---@type table<string, table> account -> settings
local loans = {}   ---@type table<integer, table> id -> open loan
local busy = {}    ---@type table<string, boolean> identifier -> a change is in progress
local applied = {} ---@type table<string, integer> identifier -> time of their last application
local APPLY_COOLDOWN <const> = 60

local scoreCfg = {
    start = Config.score.start, min = Config.score.min, max = Config.score.max, onTime = Config.score.onTime,
    paidOff = Config.score.paidOff, missed = Config.score.missed, default = Config.score.default,
    grace = Config.graceHours * 3600, lateFeePercent = Config.lateFeePercent, defaultAfter = Config.defaultAfter,
}

local function now() return os.time() end
local function money(n) return Config.currency .. tostring(math.floor(n)):reverse():gsub('(%d%d%d)', '%1,'):reverse():gsub('^,', '') end

-- Database ------------------------------------------------------------------------------------------------------

MySQL.transaction.await({
    { query = [[CREATE TABLE IF NOT EXISTS `blue_loans_lenders` (
        `account` VARCHAR(50) NOT NULL PRIMARY KEY,
        `label` VARCHAR(64) NOT NULL,
        `max_amount` INT NOT NULL DEFAULT 50000,
        `max_rate` INT NOT NULL DEFAULT 25,
        `max_payments` INT NOT NULL DEFAULT 30,
        `min_score` INT NOT NULL DEFAULT 0,
        `min_grade` INT NOT NULL DEFAULT -1,
        `purposes` VARCHAR(255) NOT NULL DEFAULT '',
        `enabled` TINYINT NOT NULL DEFAULT 1)]] },
    { query = [[CREATE TABLE IF NOT EXISTS `blue_loans` (
        `id` INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
        `identifier` VARCHAR(64) NOT NULL,
        `borrower` VARCHAR(100) NOT NULL,
        `lender` VARCHAR(50) NOT NULL,
        `status` VARCHAR(16) NOT NULL,
        `requested` INT NOT NULL,
        `requested_payments` INT NOT NULL,
        `reason` VARCHAR(255) NOT NULL DEFAULT '',
        `purpose` VARCHAR(32) NOT NULL DEFAULT 'personal',
        `principal` INT NOT NULL DEFAULT 0,
        `rate` INT NOT NULL DEFAULT 0,
        `total` INT NOT NULL DEFAULT 0,
        `paid` INT NOT NULL DEFAULT 0,
        `payments` INT NOT NULL DEFAULT 0,
        `installment` INT NOT NULL DEFAULT 0,
        `interval` INT NOT NULL DEFAULT 0,
        `next_due` INT NOT NULL DEFAULT 0,
        `overdue` INT NOT NULL DEFAULT 0,
        `late` INT NOT NULL DEFAULT 0,
        `missed` INT NOT NULL DEFAULT 0,
        `stretch` INT NOT NULL DEFAULT 0,
        `defaulted` TINYINT NOT NULL DEFAULT 0,
        `banker` VARCHAR(64) NULL,
        `banker_name` VARCHAR(100) NULL,
        `created_at` INT NOT NULL,
        `updated_at` INT NOT NULL,
        `expires_at` INT NOT NULL DEFAULT 0,
        INDEX `identifier` (`identifier`),
        INDEX `status` (`status`))]] },
    { query = [[CREATE TABLE IF NOT EXISTS `blue_loans_events` (
        `id` INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
        `loan` INT NOT NULL,
        `identifier` VARCHAR(64) NOT NULL,
        `kind` VARCHAR(16) NOT NULL,
        `amount` INT NOT NULL DEFAULT 0,
        `at` INT NOT NULL,
        INDEX `identifier` (`identifier`),
        INDEX `loan` (`loan`))]] },
})

-- Columns added after 0.1.0, for tables made by it.
local function addColumn(tableName, column, definition)
    local found = MySQL.scalar.await([[SELECT 1 FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?]], { tableName, column })
    if not found then MySQL.query.await(('ALTER TABLE `%s` ADD COLUMN `%s` %s'):format(tableName, column, definition)) end
end
addColumn('blue_loans_lenders', 'purposes', "VARCHAR(255) NOT NULL DEFAULT ''")
addColumn('blue_loans', 'purpose', "VARCHAR(32) NOT NULL DEFAULT 'personal'")
-- Credit reports count a person's events by kind. IF NOT EXISTS is MariaDB: on MySQL it fails and is skipped.
pcall(MySQL.query.await, 'CREATE INDEX IF NOT EXISTS idx_ident_kind ON blue_loans_events (identifier, kind)')

local PURPOSE = {} ---@type table<string, string> id -> label
for _, purpose in ipairs(Config.purposes) do PURPOSE[purpose.id] = purpose.label end

---The purposes a lender gives, as ids in config order. Empty in the database (lenders from 0.1.0) means all.
local function offers(lender)
    local list = {}
    for _, purpose in ipairs(Config.purposes) do
        if lender.purposes == '' or (',' .. lender.purposes .. ','):find(',' .. purpose.id .. ',', 1, true) then list[#list + 1] = purpose.id end
    end
    return list
end

local function gives(lender, purpose)
    for _, id in ipairs(offers(lender)) do
        if id == purpose then return true end
    end
    return false
end

local function purposeList(lender)
    local list = {}
    for i, id in ipairs(offers(lender)) do list[i] = { id = id, label = PURPOSE[id] } end
    return list
end

for _, row in ipairs(MySQL.query.await('SELECT * FROM blue_loans_lenders') or {}) do
    row.enabled = row.enabled == 1 or row.enabled == true
    lenders[row.account] = row
end
for _, row in ipairs(MySQL.query.await("SELECT * FROM blue_loans WHERE status IN ('applied','offered','active','defaulted')") or {}) do
    row.banker, row.banker_name = row.banker or '', row.banker_name or ''
    row.defaulted = (row.defaulted == 1 or row.defaulted == true) and 1 or 0
    loans[row.id] = row
end

local SAVED <const> = { 'status', 'principal', 'rate', 'total', 'paid', 'payments', 'installment', 'interval', 'next_due',
    'overdue', 'late', 'missed', 'stretch', 'defaulted', 'banker', 'banker_name', 'expires_at' }
local SAVE_QUERY <const> = ('UPDATE blue_loans SET %s, updated_at = ? WHERE id = ?'):format(table.concat((function()
    local set = {}
    for i, field in ipairs(SAVED) do set[i] = ('`%s` = ?'):format(field) end
    return set
end)(), ', '))

---One try to write the loan as it is now. False when the database refuses or does not answer within 10 seconds:
---oxmysql never answers when it gets no connection.
local function write(loan)
    local values = {}
    -- Never a nil: a hole in the list would shift every value after it.
    for i, field in ipairs(SAVED) do values[i] = loan[field] or '' end
    values[#values + 1] = now()
    values[#values + 1] = loan.id
    local p, answered = promise.new(), false
    local function answer(ok, affected)
        if answered then return end
        answered = true
        p:resolve(ok == true and affected ~= nil)
    end
    Citizen.CreateThreadNow(function() answer(pcall(MySQL.prepare.await, SAVE_QUERY, values)) end)
    SetTimeout(10000, answer)
    return Citizen.Await(p)
end

local saving, changed = {}, {}

---Writes the loan. One save per loan at a time and the newest last: oxmysql does not keep the order of statements
---sent together, so an older state could be stored last. A save that failed is sent again every 5 seconds.
---With `wait` it is one try, and the answer says whether the database took it.
local function save(loan, wait)
    local id = loan.id
    if not OPEN[loan.status] then loans[id] = nil end
    while saving[id] do
        if not wait then
            changed[id] = true -- the one on its way writes once more when it is done
            return
        end
        Wait(50)
    end
    saving[id] = true
    local function run()
        local ok = write(loan)
        while not wait and (not ok or changed[id]) do
            if not ok then Wait(5000) end
            changed[id] = nil
            ok = write(loan)
        end
        saving[id] = nil
        return ok
    end
    if not wait then return CreateThread(run) end
    local ok = run()
    if changed[id] then
        changed[id] = nil
        save(loan)
    end
    return ok
end

local function record(loan, kind, amount)
    MySQL.insert('INSERT INTO blue_loans_events (loan, identifier, kind, amount, at) VALUES (?, ?, ?, ?, ?)',
        { loan.id, loan.identifier, kind, math.floor(amount or 0), now() })
end

local function fire(what, loan, amount, src)
    TriggerEvent('blue_loans:' .. what, loan, amount)
    local ok, err = pcall(Custom.onLoan, what, loan, amount, src)
    if not ok then print(('^1[blue_loans] Custom.onLoan failed: %s^0'):format(err)) end
end

-- A notice that fails must never stop the money code around it from saving.
local function notify(src, title, text, kind)
    local ok, err = pcall(Custom.notify, src, title, text, kind)
    if not ok then print(('^1[blue_loans] Custom.notify failed: %s^0'):format(err)) end
end

local function notifyBorrower(loan, text, kind)
    local src = Bridge.source(loan.identifier)
    if src then notify(src, 'Loans', text, kind) end
end

-- Lender accounts (Renewed-Banking) -----------------------------------------------------------------------------

---Balance of the lender's account, or nil when Renewed-Banking or the account is not there.
local function balance(account)
    if GetResourceState(RENEWED) ~= 'started' then return end
    local amount = exports[RENEWED]:getAccountMoney(account)
    return type(amount) == 'number' and amount or nil
end

local function statement(account, amount, message, issuer, receiver, kind)
    exports[RENEWED]:handleTransaction(account, 'Loans', amount, message, issuer, receiver, kind)
end

-- Credit --------------------------------------------------------------------------------------------------------

local KIND_STAT <const> = { on_time = 'onTime', paid_off = 'paidOff', missed = 'missed', default = 'defaults' }

---@return { score: integer, band: string, onTime: integer, paidOff: integer, missed: integer, defaults: integer, debt: integer, open: integer }
local function report(identifier)
    local stats = { onTime = 0, paidOff = 0, missed = 0, defaults = 0 }
    for _, row in ipairs(MySQL.query.await("SELECT kind, COUNT(*) AS n FROM blue_loans_events WHERE identifier = ? AND kind IN ('on_time','paid_off','missed','default') GROUP BY kind", { identifier }) or {}) do
        stats[KIND_STAT[row.kind]] = row.n
    end
    local debt, open = 0, 0
    for _, loan in pairs(loans) do
        if loan.identifier == identifier and (loan.status == 'active' or loan.status == 'defaulted') then
            debt = debt + Rules.remaining(loan)
            open = open + 1
        end
    end
    stats.score = Rules.score(stats, scoreCfg)
    stats.band = Rules.band(stats.score, Config.bands)
    stats.debt, stats.open = debt, open
    return stats
end

local function hasDefaulted(identifier)
    for _, loan in pairs(loans) do
        if loan.identifier == identifier and loan.status == 'defaulted' then return true end
    end
    return false
end

---Can this person apply to this lender for this amount and purpose? Checked again when they accept an offer.
---@return boolean, string? reason
local function canBorrow(identifier, account, amount, purpose)
    local lender = lenders[account]
    if not lender or not lender.enabled then return false, 'That lender is not taking applications' end
    if purpose and not gives(lender, purpose) then
        return false, ('%s does not give %s loans'):format(lender.label, (PURPOSE[purpose] or purpose):lower())
    end
    if amount and (amount < 1 or amount > lender.max_amount) then return false, ('%s lends up to %s'):format(lender.label, money(lender.max_amount)) end
    if Config.blockIfDefaulted and hasDefaulted(identifier) then return false, 'You have a defaulted loan to pay off first' end
    local credit = report(identifier)
    if credit.open >= Config.maxOpenLoans then return false, ('You can have %d loans at a time'):format(Config.maxOpenLoans) end
    if credit.score < lender.min_score then return false, ('%s needs a credit score of %d'):format(lender.label, lender.min_score) end
    return true
end

-- Who may do what -----------------------------------------------------------------------------------------------

---@param desk boolean? true when the player opens the desk or acts on it, so Custom.canManage can check where they are
local function canManage(src, account, desk)
    local lender = lenders[account]
    if not lender then return false end
    local job = Bridge.job(src)
    local default = job ~= nil and job.name == account and (job.boss or (lender.min_grade >= 0 and job.grade >= lender.min_grade))
    local ok, allowed = pcall(Custom.canManage, src, account, default == true, desk == true)
    return ok and allowed == true
end

local function managed(src, desk)
    local list = {}
    for account, lender in pairs(lenders) do
        if lender.enabled and canManage(src, account, desk) then list[#list + 1] = account end
    end
    return list
end

local function refreshDesk(src)
    local desk = #managed(src) > 0
    local state = Player(src).state
    if state.loanDesk ~= desk then state:set('loanDesk', desk, true) end
end

-- What the screens get ------------------------------------------------------------------------------------------

local function view(loan)
    local lender = lenders[loan.lender]
    return {
        id = loan.id, lender = loan.lender, lenderLabel = lender and lender.label or loan.lender, borrower = loan.borrower,
        status = loan.status, requested = loan.requested, requestedPayments = loan.requested_payments, reason = loan.reason,
        purpose = loan.purpose, purposeLabel = PURPOSE[loan.purpose] or loan.purpose,
        principal = loan.principal, rate = loan.rate, total = loan.total, paid = loan.paid, remaining = Rules.remaining(loan),
        payments = loan.payments, installment = loan.installment, interval = math.floor(loan.interval / 3600),
        nextDue = loan.next_due, overdue = loan.overdue, missed = loan.missed, banker = loan.banker_name,
        createdAt = loan.created_at, expiresAt = loan.expires_at,
    }
end

local function lenderList()
    local list = {}
    for account, lender in pairs(lenders) do
        if lender.enabled then
            list[#list + 1] = { account = account, label = lender.label, maxAmount = lender.max_amount,
                maxPayments = lender.max_payments, maxRate = lender.max_rate, minScore = lender.min_score, purposes = purposeList(lender) }
        end
    end
    table.sort(list, function(a, b) return a.label < b.label end)
    return list
end

-- Callbacks -----------------------------------------------------------------------------------------------------

local function int(value, low, high)
    value = tonumber(value)
    value = value and math.tointeger(value)
    if not value or value < low or value > high then return end
    return value
end

---Runs a change for one person at a time, so a double click cannot apply or accept twice.
local function locked(identifier, fn)
    if busy[identifier] then return { ok = false, error = 'Still working on your last request' } end
    busy[identifier] = true
    local ok, result = pcall(fn)
    busy[identifier] = nil
    if not ok then
        print(('^1[blue_loans] %s^0'):format(result))
        return { ok = false, error = 'Something went wrong' }
    end
    return result
end

local function own(src, id, statuses)
    local loan = loans[tonumber(id) or -1]
    if not loan or loan.identifier ~= Bridge.identifier(src) or not statuses[loan.status] then return end
    return loan
end

lib.callback.register('blue_loans:borrower', function(src)
    local identifier = Bridge.identifier(src)
    if not identifier then return end
    local mine = {}
    for _, loan in pairs(loans) do
        if loan.identifier == identifier then mine[#mine + 1] = view(loan) end
    end
    for _, row in ipairs(MySQL.query.await(('SELECT * FROM blue_loans WHERE identifier = ? AND status IN (%s) ORDER BY updated_at DESC LIMIT 10'):format(CLOSED_LIST), { identifier }) or {}) do
        mine[#mine + 1] = view(row)
    end
    table.sort(mine, function(a, b) return a.id > b.id end)
    return { credit = report(identifier), lenders = lenderList(), loans = mine, bank = Bridge.bank(src), currency = Config.currency, now = now() }
end)

lib.callback.register('blue_loans:apply', function(src, data)
    local identifier = Bridge.identifier(src)
    if not identifier or type(data) ~= 'table' then return { ok = false, error = 'That did not work' } end
    return locked(identifier, function()
        local lender = lenders[data.lender]
        local amount = lender and int(data.amount, 1, lender.max_amount)
        local payments = lender and int(data.payments, 1, lender.max_payments)
        -- Whole characters only: a cut UTF-8 character would make the insert fail.
        local reason = type(data.reason) == 'string' and utf8.len(data.reason) and data.reason:gsub('%s+', ' ') or ''
        local cut = utf8.offset(reason, Config.maxReasonLength + 1)
        if cut then reason = reason:sub(1, cut - 1) end
        if applied[identifier] and now() - applied[identifier] < APPLY_COOLDOWN then
            return { ok = false, error = 'Wait a minute before applying again' }
        end
        if not lender or not amount or not payments then return { ok = false, error = 'Check the amount and number of payments' } end
        local purpose = type(data.purpose) == 'string' and PURPOSE[data.purpose] and data.purpose
        if not purpose then return { ok = false, error = 'Pick what the loan is for' } end
        local ok, why = canBorrow(identifier, data.lender, amount, purpose)
        if not ok then return { ok = false, error = why } end
        for _, loan in pairs(loans) do
            if loan.identifier == identifier and loan.lender == data.lender and (loan.status == 'applied' or loan.status == 'offered') then
                return { ok = false, error = 'You already have an application with ' .. lender.label }
            end
        end
        local t = now()
        local loan = { identifier = identifier, borrower = Bridge.name(src), lender = data.lender, status = 'applied',
            requested = amount, requested_payments = payments, reason = reason, purpose = purpose, principal = 0, rate = 0, total = 0, paid = 0,
            payments = 0, installment = 0, interval = 0, next_due = 0, overdue = 0, late = 0, missed = 0, stretch = 0,
            defaulted = 0, banker = '', banker_name = '', created_at = t, updated_at = t, expires_at = t + Config.applicationHours * 3600 }
        loan.id = MySQL.insert.await([[INSERT INTO blue_loans (identifier, borrower, lender, status, requested, requested_payments,
            reason, purpose, created_at, updated_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)]],
            { identifier, loan.borrower, loan.lender, loan.status, amount, payments, reason, purpose, t, t, loan.expires_at })
        if not loan.id then return { ok = false, error = 'Something went wrong' } end
        loans[loan.id] = loan
        applied[identifier] = now()
        fire('applied', loan, amount, src)
        for _, id in ipairs(Bridge.players()) do
            local banker = tonumber(id)
            if banker ~= src and canManage(banker, loan.lender) then
                notify(banker, lender.label, ('New loan application: %s for %s'):format(loan.borrower, money(amount)))
            end
        end
        return { ok = true }
    end)
end)

-- The borrower withdraws an application or turns down an offer.
lib.callback.register('blue_loans:cancel', function(src, data)
    local identifier = Bridge.identifier(src)
    if not identifier then return { ok = false, error = 'That did not work' } end
    return locked(identifier, function()
        local loan = own(src, type(data) == 'table' and data.id, { applied = true, offered = true })
        if not loan then return { ok = false, error = 'That loan cannot be cancelled' } end
        loan.status = loan.status == 'offered' and 'declined' or 'cancelled'
        save(loan)
        fire(loan.status, loan, 0, src)
        return { ok = true }
    end)
end)

lib.callback.register('blue_loans:accept', function(src, data)
    local identifier = Bridge.identifier(src)
    if not identifier then return { ok = false, error = 'That did not work' } end
    return locked(identifier, function()
        -- The only wait comes first: from the checks below to the money moving nothing can change the loan.
        local credit = report(identifier)
        local loan = own(src, type(data) == 'table' and data.id, { offered = true })
        if not loan then return { ok = false, error = 'That offer is gone' } end
        if loan.expires_at <= now() then return { ok = false, error = 'That offer has expired' } end
        local lender = lenders[loan.lender]
        if not lender or not lender.enabled then return { ok = false, error = 'That lender is not lending right now' } end
        if credit.open >= Config.maxOpenLoans then return { ok = false, error = ('You can have %d loans at a time'):format(Config.maxOpenLoans) } end
        if Config.blockIfDefaulted and hasDefaulted(identifier) then return { ok = false, error = 'You have a defaulted loan to pay off first' } end
        local available = balance(loan.lender)
        if not available or available < loan.principal then return { ok = false, error = lender.label .. ' cannot pay this loan out right now' } end

        -- Money moves with no wait in between, so nothing else can take the lender's money halfway.
        if not exports[RENEWED]:removeAccountMoney(loan.lender, loan.principal) then
            return { ok = false, error = lender.label .. ' cannot pay this loan out right now' }
        end
        if not Bridge.addBank(src, loan.principal, ('Loan from %s'):format(lender.label)) then
            exports[RENEWED]:addAccountMoney(loan.lender, loan.principal)
            return { ok = false, error = 'Your bank account could not take the money' }
        end
        -- The line belongs to the money: written before any wait, so both leave the bank in the same save.
        statement(loan.lender, loan.principal, ('Loan #%d to %s'):format(loan.id, loan.borrower), lender.label, loan.borrower, 'withdraw')
        local t = now()
        loan.status = 'active'
        loan.next_due = t + loan.interval
        loan.expires_at = 0
        local unsaved = false
        if not save(loan, true) then
            -- Not saved: undo, or after a restart the offer would be back and could be paid out twice.
            -- Only from the same character: the save can take longer than a logout.
            if Bridge.identifier(src) == identifier and Bridge.removeBank(src, loan.principal, 'Loan payout undone') then
                if exports[RENEWED]:addAccountMoney(loan.lender, loan.principal) then
                    statement(loan.lender, loan.principal, ('Loan #%d not recorded, payout undone'):format(loan.id), loan.borrower, lender.label, 'deposit')
                else
                    print(('^1[blue_loans] loan #%d: the payout of $%d was taken back from %s, but the account %s did not take it^0'):format(loan.id, loan.principal, loan.identifier, loan.lender))
                end
                loan.status, loan.next_due, loan.expires_at = 'offered', 0, t + 60
                save(loan) -- a save without an answer can still arrive: this one is stored after it
                return { ok = false, error = 'The bank could not record the loan: try again' }
            end
            -- The borrower already moved the money: the loan stays active so it is still owed, and is saved again.
            print(('^1[blue_loans] loan #%d paid out to %s but not saved, and the payout could not be taken back: kept active^0'):format(loan.id, loan.identifier))
            save(loan)
            unsaved = true
        end
        record(loan, 'start', loan.principal)
        fire('started', loan, loan.principal, src)
        if unsaved then return { ok = false, error = 'The loan was paid out but the bank could not record it: tell staff' } end
        return { ok = true, message = ('%s is in your bank. First payment of %s due in %d hours'):format(money(loan.principal), money(loan.installment), math.floor(loan.interval / 3600)) }
    end)
end)

---Takes `amount` from the borrower (online, `src`), pays the lender and saves the loan. Returns the amount taken, 0
---if it could not.
local function collect(loan, src, amount, why)
    amount = math.min(math.floor(amount), math.floor(Bridge.bank(src)), Rules.remaining(loan))
    if amount < 1 or not balance(loan.lender) then return 0 end
    local lender = lenders[loan.lender]
    local label = lender and lender.label or loan.lender
    if not Bridge.removeBank(src, amount, ('%s to %s (loan #%d)'):format(why, label, loan.id)) then return 0 end
    if not exports[RENEWED]:addAccountMoney(loan.lender, amount) then
        -- The lender's account is gone or full: nothing is paid off, the money goes back.
        Bridge.addBank(src, amount, ('Loan #%d: payment returned'):format(loan.id))
        return 0
    end
    statement(loan.lender, amount, ('Loan #%d %s'):format(loan.id, why:lower()), loan.borrower, label, 'deposit')
    record(loan, 'payment', amount)
    local done = {}
    for _, e in ipairs(Rules.pay(loan, amount)) do
        if e.kind ~= 'late' then record(loan, e.kind, e.amount) end
        if e.kind == 'paid_off' or e.kind == 'cleared' then done[#done + 1] = e.kind end
    end
    -- Saved before anything else runs, so the payment is on record whatever a notice or hook does.
    save(loan)
    for _, kind in ipairs(done) do
        notify(src, 'Loans', ('Loan #%d with %s is paid off'):format(loan.id, label), 'success')
        fire(kind, loan, loan.paid, src)
    end
    fire('payment', loan, amount, src)
    return amount
end

lib.callback.register('blue_loans:pay', function(src, data)
    local identifier = Bridge.identifier(src)
    if not identifier or type(data) ~= 'table' then return { ok = false, error = 'That did not work' } end
    return locked(identifier, function()
        local loan = own(src, data.id, { active = true, defaulted = true })
        if not loan then return { ok = false, error = 'That loan is not open' } end
        local amount = int(data.amount, 1, Rules.remaining(loan))
        if not amount then return { ok = false, error = ('Pay between %s and %s'):format(money(1), money(Rules.remaining(loan))) } end
        if Bridge.bank(src) < amount then return { ok = false, error = 'You do not have that much in your bank' } end
        local taken = collect(loan, src, amount, 'Payment')
        if taken < 1 then return { ok = false, error = 'The payment did not go through' } end
        return { ok = true, message = loan.status == 'paid' and 'Loan paid off' or ('Paid %s'):format(money(taken)) }
    end)
end)

-- Loan desk -----------------------------------------------------------------------------------------------------

lib.callback.register('blue_loans:desk', function(src)
    local accounts = managed(src, true)
    if #accounts == 0 then return end
    local desk = { lenders = {}, applications = {}, loans = {}, currency = Config.currency, now = now(),
        interval = Config.interval, me = Bridge.identifier(src) }
    local mine = {}
    for _, account in ipairs(accounts) do
        local lender = lenders[account]
        mine[account] = true
        desk.lenders[#desk.lenders + 1] = { account = account, label = lender.label, balance = balance(account) or 0,
            maxAmount = lender.max_amount, maxRate = lender.max_rate, maxPayments = lender.max_payments, minScore = lender.min_score,
            purposes = purposeList(lender) }
    end
    local credits = {}
    for _, loan in pairs(loans) do
        if mine[loan.lender] then
            local entry = view(loan)
            entry.self = loan.identifier == desk.me
            if loan.status == 'applied' or loan.status == 'offered' then
                credits[loan.identifier] = credits[loan.identifier] or report(loan.identifier)
                entry.credit = credits[loan.identifier]
                desk.applications[#desk.applications + 1] = entry
            else
                desk.loans[#desk.loans + 1] = entry
            end
        end
    end
    table.sort(desk.applications, function(a, b) return a.id < b.id end)
    -- Defaulted first, then overdue, then by next payment.
    table.sort(desk.loans, function(a, b)
        local ra = (a.status == 'defaulted' and 0) or (a.overdue > 0 and 1) or 2
        local rb = (b.status == 'defaulted' and 0) or (b.overdue > 0 and 1) or 2
        if ra ~= rb then return ra < rb end
        return a.nextDue < b.nextDue
    end)
    desk.me = nil
    return desk
end)

local function deskLoan(src, id, statuses)
    local loan = loans[tonumber(id) or -1]
    if not loan or not statuses[loan.status] or not canManage(src, loan.lender, true) then return end
    return loan
end

lib.callback.register('blue_loans:offer', function(src, data)
    if type(data) ~= 'table' then return { ok = false, error = 'That did not work' } end
    local loan = deskLoan(src, data.id, { applied = true })
    if not loan then return { ok = false, error = 'That application is gone' } end
    if loan.identifier == Bridge.identifier(src) then return { ok = false, error = 'You cannot approve your own loan' } end
    local lender = lenders[loan.lender]
    local amount = int(data.amount, 1, lender.max_amount)
    local rate = int(data.rate, 0, lender.max_rate)
    local payments = int(data.payments, 1, lender.max_payments)
    local hours = int(data.interval, Config.interval.min, Config.interval.max)
    if not amount then return { ok = false, error = ('Amount must be %s to %s'):format(money(1), money(lender.max_amount)) } end
    if not rate then return { ok = false, error = ('Interest must be 0 to %d%%'):format(lender.max_rate) } end
    if not payments then return { ok = false, error = ('Payments must be 1 to %d'):format(lender.max_payments) } end
    if not hours then return { ok = false, error = ('Time between payments must be %d to %d hours'):format(Config.interval.min, Config.interval.max) } end
    local ok, why = canBorrow(loan.identifier, loan.lender, amount)
    if not ok then return { ok = false, error = 'They cannot borrow: ' .. (why:gsub('^You', 'they')) } end
    -- canBorrow waited on the database: the application may have been cancelled or expired meanwhile.
    if loans[loan.id] ~= loan or loan.status ~= 'applied' then return { ok = false, error = 'That application is gone' } end
    local available = balance(loan.lender)
    if not available or available < amount then return { ok = false, error = ('%s only holds %s'):format(lender.label, money(available or 0)) } end

    loan.principal, loan.rate, loan.payments, loan.interval = amount, rate, payments, hours * 3600
    loan.total, loan.installment = Rules.terms(amount, rate, payments)
    loan.status = 'offered'
    loan.banker, loan.banker_name = Bridge.identifier(src), Bridge.name(src)
    loan.expires_at = now() + Config.offerHours * 3600
    save(loan)
    fire('offered', loan, amount, src)
    notifyBorrower(loan, ('%s offers you %s: %d payments of %s. Accept it at a bank teller'):format(lender.label, money(amount), payments, money(loan.installment)), 'success')
    return { ok = true }
end)

lib.callback.register('blue_loans:refuse', function(src, data)
    local loan = deskLoan(src, type(data) == 'table' and data.id, { applied = true, offered = true })
    if not loan then return { ok = false, error = 'That application is gone' } end
    loan.status = 'declined'
    loan.banker, loan.banker_name = Bridge.identifier(src), Bridge.name(src)
    save(loan)
    fire('declined', loan, 0, src)
    notifyBorrower(loan, ('%s declined your loan application'):format(lenders[loan.lender].label), 'error')
    return { ok = true }
end)

-- Admin ---------------------------------------------------------------------------------------------------------

---A lender's settings as /loansadmin and GetLender show them, or nil.
local function lenderRow(account)
    local lender = lenders[account]
    if not lender then return end
    return { account = account, label = lender.label, maxAmount = lender.max_amount, maxRate = lender.max_rate,
        maxPayments = lender.max_payments, minScore = lender.min_score, minGrade = lender.min_grade,
        purposes = offers(lender), enabled = lender.enabled }
end

-- Everything /loansadmin shows: the lenders with what they have out, and the business accounts that could lend.
lib.callback.register('blue_loans:admin', function(src)
    if not Custom.isAdmin(src) then return end
    local stats = {}
    for _, loan in pairs(loans) do
        local s = stats[loan.lender] or { active = 0, defaulted = 0, waiting = 0, out = 0 }
        stats[loan.lender] = s
        if loan.status == 'active' or loan.status == 'defaulted' then
            s[loan.status] = s[loan.status] + 1
            s.out = s.out + Rules.remaining(loan)
        else
            s.waiting = s.waiting + 1
        end
    end
    local list = {}
    for account in pairs(lenders) do
        local s = stats[account] or { active = 0, defaulted = 0, waiting = 0, out = 0 }
        local row = lenderRow(account)
        row.balance, row.active, row.defaulted, row.waiting, row.out = balance(account), s.active, s.defaulted, s.waiting, s.out
        list[#list + 1] = row
    end
    table.sort(list, function(a, b) return a.label < b.label end)
    -- Every job, with its grades and its Renewed-Banking balance (nil: no account yet, made when it becomes a lender).
    local jobs = Bridge.jobs()
    for _, job in ipairs(jobs) do job.balance = balance(job.name) end
    return { lenders = list, jobs = jobs, purposes = Config.purposes, currency = Config.currency, scoreMax = Config.score.max }
end)

---Checks and saves a lender, `data` as /loansadmin sends it. Makes the job's bank account when it has none.
local function saveLender(data)
    if type(data) ~= 'table' or type(data.account) ~= 'string' or not data.account:match('^[%w_%-]+$') or #data.account > 50 then
        return { ok = false, error = 'Account: the job name, letters, numbers and _' }
    end
    if GetResourceState(RENEWED) ~= 'started' then return { ok = false, error = 'Renewed-Banking is not running' } end
    if not exports[RENEWED]:GetJobAccount(data.account) then
        -- A job without a bank account yet gets one, named after the job.
        local job
        for _, entry in ipairs(Bridge.jobs()) do
            if entry.name == data.account then job = entry break end
        end
        if not job then return { ok = false, error = 'There is no job or business account called ' .. data.account } end
        local ok = pcall(function() return exports[RENEWED]:CreateJobAccount({ name = job.name, label = job.label }, 0) end)
        if not ok or not exports[RENEWED]:GetJobAccount(data.account) then
            return { ok = false, error = 'Renewed-Banking could not make an account for ' .. job.label }
        end
    end
    local label = type(data.label) == 'string' and data.label:sub(1, 64) or ''
    local row = {
        account = data.account, label = #label > 0 and label or data.account,
        max_amount = int(data.max_amount, 1, 100000000), max_rate = int(data.max_rate, 0, 1000),
        max_payments = int(data.max_payments, 1, 1000), min_score = int(data.min_score or 0, 0, Config.score.max),
        min_grade = int(data.min_grade, 0, 100) or -1, enabled = data.enabled ~= false,
    }
    if not row.max_amount or not row.max_rate or not row.max_payments or not row.min_score then
        return { ok = false, error = 'Check the numbers' }
    end
    local picked = {}
    for _, purpose in ipairs(Config.purposes) do
        for _, id in ipairs(type(data.purposes) == 'table' and data.purposes or {}) do
            if id == purpose.id then picked[#picked + 1] = id break end
        end
    end
    if #picked == 0 then return { ok = false, error = 'Pick at least one kind of loan it gives' } end
    row.purposes = table.concat(picked, ',')
    MySQL.prepare.await([[INSERT INTO blue_loans_lenders (account, label, max_amount, max_rate, max_payments, min_score, min_grade, purposes, enabled)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE label = VALUES(label), max_amount = VALUES(max_amount),
        max_rate = VALUES(max_rate), max_payments = VALUES(max_payments), min_score = VALUES(min_score),
        min_grade = VALUES(min_grade), purposes = VALUES(purposes), enabled = VALUES(enabled)]],
        { row.account, row.label, row.max_amount, row.max_rate, row.max_payments, row.min_score, row.min_grade, row.purposes, row.enabled and 1 or 0 })
    lenders[row.account] = row
    return { ok = true }
end

-- Removing a lender keeps its loans running: payments still go to its account.
local function removeLender(account)
    if not lenders[account] then return { ok = false, error = 'No such lender' } end
    for _, loan in pairs(loans) do
        if loan.lender == account and (loan.status == 'active' or loan.status == 'defaulted') then
            return { ok = false, error = 'It still has open loans: turn it off instead' }
        end
    end
    MySQL.prepare.await('DELETE FROM blue_loans_lenders WHERE account = ?', { account })
    lenders[account] = nil
    return { ok = true }
end

lib.callback.register('blue_loans:admin:save', function(src, data)
    if not Custom.isAdmin(src) then return { ok = false, error = 'Admins only' } end
    return saveLender(data)
end)

lib.callback.register('blue_loans:admin:remove', function(src, account)
    if not Custom.isAdmin(src) then return { ok = false, error = 'Admins only' } end
    return removeLender(account)
end)

-- Schedule ------------------------------------------------------------------------------------------------------

local function tick(dt)
    local t = now()
    for _, loan in pairs(loans) do
        if (loan.status == 'applied' or loan.status == 'offered') and loan.expires_at > 0 and loan.expires_at <= t then
            loan.status = 'expired'
            save(loan)
            fire('expired', loan, 0)
        elseif loan.status == 'active' or loan.status == 'defaulted' then
            -- No lender account to pay into (Renewed-Banking stopped, account removed): nothing comes due and
            -- nobody misses a payment until it is back.
            if not balance(loan.lender) then goto continue end
            local src = Bridge.source(loan.identifier)
            local before = loan.overdue .. ':' .. loan.next_due .. ':' .. loan.late
            local events = Rules.tick(loan, t, dt, src ~= nil, scoreCfg)
            for _, e in ipairs(events) do record(loan, e.kind, e.amount) end
            if before ~= loan.overdue .. ':' .. loan.next_due .. ':' .. loan.late or not OPEN[loan.status] then save(loan) end
            -- Notices and hooks only after the save, so a failing one never leaves a change unsaved.
            for _, e in ipairs(events) do
                if e.kind == 'missed' then
                    notifyBorrower(loan, ('Missed loan payment: a %s late fee was added'):format(money(e.amount)), 'error')
                    fire('missed', loan, e.amount)
                else
                    notifyBorrower(loan, ('Your loan #%d has defaulted: all %s is due now'):format(loan.id, money(Rules.remaining(loan))), 'error')
                    fire('defaulted', loan, Rules.remaining(loan))
                end
            end
            -- Due money is taken whenever the borrower is online and has it, including money that has just arrived.
            -- collect saves the loan itself.
            if src and loan.overdue > 0 then
                local taken = collect(loan, src, loan.overdue, 'Payment')
                if taken > 0 and loan.status ~= 'paid' then
                    notify(src, 'Loans', ('%s loan payment taken from your bank'):format(money(taken)), 'inform')
                end
            end
        end
        ::continue::
    end
    for _, id in ipairs(Bridge.players()) do refreshDesk(tonumber(id)) end
end

CreateThread(function()
    local last = now()
    while true do
        Wait(Config.tickSeconds * 1000)
        local t = now()
        local ok, err = pcall(tick, t - last)
        if not ok then print(('^1[blue_loans] tick failed: %s^0'):format(err)) end
        last = t
    end
end)

Bridge.onLoaded(function(src)
    SetTimeout(2000, function() if GetPlayerName(src) then refreshDesk(src) end end)
end)

-- Nobody is left to pay. Without this the lender could never be removed.
Bridge.onDeleted(function(identifier)
    for _, loan in pairs(loans) do
        if loan.identifier == identifier then
            loan.status = 'cancelled'
            save(loan)
        end
    end
end)

AddEventHandler('playerDropped', function()
    local identifier = Bridge.identifier(source)
    if identifier then busy[identifier], applied[identifier] = nil, nil end
end)

-- Checks for other resources ------------------------------------------------------------------------------------
-- `identifier` is the character's citizenid (Qbox/QBCore) or identifier (ESX).

exports('GetCreditScore', function(identifier)
    local credit = report(identifier)
    return credit.score, credit.band
end)

---{ score, band, onTime, paidOff, missed, defaults, debt, open }
exports('GetCreditReport', report)

---Every loan of this person, open and closed, newest first. `status` filters: 'applied', 'offered', 'active',
---'defaulted', 'paid', 'declined', 'cancelled', 'expired'. `purpose` filters: 'car', 'house'... (Config.purposes).
exports('GetLoans', function(identifier, status, purpose)
    local list = {}
    for _, loan in pairs(loans) do
        if loan.identifier == identifier and (not status or loan.status == status) then list[#list + 1] = view(loan) end
    end
    if not status or not OPEN[status] then
        local rows = status
            and MySQL.query.await('SELECT * FROM blue_loans WHERE identifier = ? AND status = ?', { identifier, status })
            or MySQL.query.await(('SELECT * FROM blue_loans WHERE identifier = ? AND status IN (%s)'):format(CLOSED_LIST), { identifier })
        for _, row in ipairs(rows or {}) do list[#list + 1] = view(row) end
    end
    if purpose then
        local only = {}
        for _, loan in ipairs(list) do
            if loan.purpose == purpose then only[#only + 1] = loan end
        end
        list = only
    end
    table.sort(list, function(a, b) return a.id > b.id end)
    return list
end)

exports('GetLoan', function(id)
    local loan = loans[id] or MySQL.single.await('SELECT * FROM blue_loans WHERE id = ?', { id })
    return loan and view(loan) or nil
end)

---Has an active or defaulted loan, optionally with one lender and/or for one purpose ('car', 'house'...).
exports('HasActiveLoan', function(identifier, lender, purpose)
    for _, loan in pairs(loans) do
        if loan.identifier == identifier and (loan.status == 'active' or loan.status == 'defaulted')
            and (not lender or loan.lender == lender) and (not purpose or loan.purpose == purpose) then
            return true
        end
    end
    return false
end)

---Has money due now that has not been paid. Returns the total overdue as well.
exports('HasOverdueLoan', function(identifier)
    local due = 0
    for _, loan in pairs(loans) do
        if loan.identifier == identifier and (loan.status == 'active' or loan.status == 'defaulted') then due = due + loan.overdue end
    end
    return due > 0, due
end)

exports('HasDefaulted', hasDefaulted)

---Has paid this loan off. False while it is open, and for loans that never started.
exports('IsLoanPaid', function(id)
    if loans[id] then return false end
    return MySQL.scalar.await("SELECT 1 FROM blue_loans WHERE id = ? AND status = 'paid'", { id }) ~= nil
end)

---Has ever paid off a loan, optionally with one lender and/or for one purpose.
exports('HasPaidLoan', function(identifier, lender, purpose)
    return MySQL.scalar.await([[SELECT 1 FROM blue_loans WHERE identifier = ? AND status = 'paid'
        AND (? = '' OR lender = ?) AND (? = '' OR purpose = ?) LIMIT 1]],
        { identifier, lender or '', lender or '', purpose or '', purpose or '' }) ~= nil
end)

---Everything still owed on active and defaulted loans.
exports('GetDebt', function(identifier)
    return report(identifier).debt
end)

---Could this person apply to this lender (for this amount and purpose)? Returns false and the reason when not.
exports('CanBorrow', function(identifier, lender, amount, purpose)
    return canBorrow(identifier, lender, amount, purpose)
end)

exports('GetLenders', lenderList)

---The kinds of loan in config.lua: { { id, label } }.
exports('GetPurposes', function() return Config.purposes end)

---{ account, label, maxAmount, maxRate, maxPayments, minScore, minGrade, purposes = { ids }, enabled }, or nil.
exports('GetLender', lenderRow)

---Changes a lender, or makes one, with `values` in GetLender's fields over its current settings or the defaults.
---A job without a bank account gets one. Returns { ok = true } or { ok = false, error = 'sentence' }.
exports('SetLender', function(account, values)
    if type(values) ~= 'table' then return { ok = false, error = 'Values: a table of lender settings' } end
    local row = lenderRow(account)
    if not row then
        local all = {}
        for i, purpose in ipairs(Config.purposes) do all[i] = purpose.id end
        row = { label = '', maxAmount = 50000, maxRate = 25, maxPayments = 30, minScore = 0, minGrade = -1, purposes = all, enabled = true }
    end
    for key in pairs(row) do
        if key ~= 'account' and values[key] ~= nil then row[key] = values[key] end
    end
    return saveLender({ account = account, label = row.label, max_amount = row.maxAmount, max_rate = row.maxRate,
        max_payments = row.maxPayments, min_score = row.minScore, min_grade = row.minGrade, purposes = row.purposes,
        enabled = row.enabled })
end)

---Removes a lender. Refuses while it has active or defaulted loans. Returns { ok = true } or { ok = false, error }.
exports('RemoveLender', removeLender)

---Defaulted loans of a person with lender and amount owed, for police or court screens.
exports('GetDefaults', function(identifier)
    local list = {}
    for _, loan in pairs(loans) do
        if loan.identifier == identifier and loan.status == 'defaulted' then
            list[#list + 1] = { id = loan.id, lender = lenders[loan.lender] and lenders[loan.lender].label or loan.lender,
                purpose = PURPOSE[loan.purpose] or loan.purpose, owed = Rules.remaining(loan) }
        end
    end
    return list
end)

if Config.versionCheck ~= false and lib and lib.versionCheck then
    lib.versionCheck('JustBlueDolphin/blue_loans')
end
