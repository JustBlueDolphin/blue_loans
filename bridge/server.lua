-- Framework bridge: Qbox, QBCore or ESX, found at start. Everything framework-specific the loans need is here.
Bridge = {}

local framework
if GetResourceState('qbx_core') ~= 'missing' then
    framework = 'qbx'
elseif GetResourceState('qb-core') ~= 'missing' then
    framework = 'qb'
elseif GetResourceState('es_extended') ~= 'missing' then
    framework = 'esx'
else
    error('blue_loans needs qbx_core, qb-core or es_extended')
end
Bridge.framework = framework

local QBCore, ESX
if framework == 'qb' then QBCore = exports['qb-core']:GetCoreObject() end
if framework == 'esx' then ESX = exports.es_extended:getSharedObject() end

local function player(src)
    if framework == 'qbx' then return exports.qbx_core:GetPlayer(src) end
    if framework == 'qb' then return QBCore.Functions.GetPlayer(src) end
    return ESX.GetPlayerFromId(src)
end

---The character's id: citizenid on Qbox/QBCore, identifier on ESX. Renewed-Banking uses the same.
function Bridge.identifier(src)
    local p = player(src)
    if not p then return end
    return framework == 'esx' and p.identifier or p.PlayerData.citizenid
end

function Bridge.name(src)
    local p = player(src)
    if not p then return 'Someone' end
    if framework == 'esx' then return p.getName() end
    local info = p.PlayerData.charinfo
    return ('%s %s'):format(info.firstname, info.lastname)
end

---Server id of an online character, or nil.
function Bridge.source(identifier)
    local p
    if framework == 'qbx' then p = exports.qbx_core:GetPlayerByCitizenId(identifier)
    elseif framework == 'qb' then p = QBCore.Functions.GetPlayerByCitizenId(identifier)
    else p = ESX.GetPlayerFromIdentifier(identifier) end
    if not p then return end
    return framework == 'esx' and p.source or p.PlayerData.source
end

function Bridge.bank(src)
    local p = player(src)
    if not p then return 0 end
    if framework == 'esx' then
        local account = p.getAccount('bank')
        return account and account.money or 0
    end
    return p.PlayerData.money.bank or 0
end

---Takes money from the character's bank. False when they do not have it.
function Bridge.removeBank(src, amount, reason)
    local p = player(src)
    if not p or Bridge.bank(src) < amount then return false end
    if framework == 'esx' then
        p.removeAccountMoney('bank', amount, reason)
        return true
    end
    return p.Functions.RemoveMoney('bank', amount, reason) ~= false
end

function Bridge.addBank(src, amount, reason)
    local p = player(src)
    if not p then return false end
    if framework == 'esx' then
        p.addAccountMoney('bank', amount, reason)
        return true
    end
    return p.Functions.AddMoney('bank', amount, reason) ~= false
end

---The character's job and whether their grade may handle the job's bank.
---shortcut: primary job only, not Qbox multi-job. Upgrade by reading PlayerData.jobs if lenders' staff hold it second.
---@return { name: string, grade: integer, boss: boolean }?
function Bridge.job(src)
    local p = player(src)
    if not p then return end
    if framework == 'esx' then
        return { name = p.job.name, grade = tonumber(p.job.grade) or 0, boss = p.job.grade_name == 'boss' }
    end
    local job = p.PlayerData.job
    return { name = job.name, grade = tonumber(job.grade.level) or 0, boss = job.isboss == true or job.bankAuth == true }
end

---Every job: { name, label, grades = { { level, name, boss } } }, grades lowest first.
function Bridge.jobs()
    local source
    if framework == 'qbx' then source = exports.qbx_core:GetJobs()
    elseif framework == 'qb' then source = QBCore.Shared.Jobs
    else source = ESX.GetJobs() end
    local list = {}
    for name, job in pairs(source or {}) do
        local grades = {}
        for level, grade in pairs(job.grades or {}) do
            level = tonumber(framework == 'esx' and grade.grade or level)
            if level then
                grades[#grades + 1] = {
                    level = level,
                    name = grade.label or grade.name or tostring(level),
                    boss = grade.isboss == true or grade.bankAuth == true or grade.name == 'boss',
                }
            end
        end
        table.sort(grades, function(a, b) return a.level < b.level end)
        list[#list + 1] = { name = name, label = job.label or name, grades = grades }
    end
    table.sort(list, function(a, b) return a.label:lower() < b.label:lower() end)
    return list
end

---Every online server id.
function Bridge.players()
    return GetPlayers()
end

-- Fires `cb(src)` when a character loads, for each framework.
function Bridge.onLoaded(cb)
    if framework == 'esx' then
        AddEventHandler('esx:playerLoaded', function(src) cb(src) end)
    else
        AddEventHandler('QBCore:Server:PlayerLoaded', function(p) cb(p.PlayerData.source) end)
    end
end

---Fires `cb(identifier)` after a character is deleted. Only Qbox tells other resources (qbx_core 1.24.1 and newer).
function Bridge.onDeleted(cb)
    if framework == 'qbx' then AddEventHandler('qbx_core:server:characterDeleted', cb) end
end
