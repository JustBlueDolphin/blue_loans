# Blue Loans

Player-run loans and credit scores for [Renewed-Banking](https://github.com/Renewed-Scripts/Renewed-Banking).
Players apply at a bank teller, bankers make offers from a loan desk, and every loan is paid **out of a real
business account**. Payments, interest and late fees go back into it. Works on Qbox, QBCore and ESX.

**Made with AI**: this resource's code, tests and documentation were created with AI assistance at
JustBlueDolphin's request. Renewed-Banking, ox_lib, ox_target and oxmysql belong to their authors. Blue Loans
contains none of their code: it only calls Renewed-Banking's exports, and its screens are new and styled to match it.

**Alpha:** the loan maths and the money side of the server have automated tests. The in-game flow (targets, screens)
still needs testing on a live server before a stable release.

## Requirements

- [Renewed-Banking](https://github.com/Renewed-Scripts/Renewed-Banking) (the lenders' accounts live there)
- [ox_lib](https://github.com/overextended/ox_lib), [ox_target](https://github.com/overextended/ox_target), [oxmysql](https://github.com/overextended/oxmysql)
- One of: qbx_core, qb-core, es_extended

## Install

1. Put the folder in your resources as `blue_loans` (the name matters for exports).
2. In `server.cfg`, after Renewed-Banking:

   ```cfg
   ensure blue_loans
   add_ace group.admin blue_loans.admin allow
   ```

3. Start the server. The tables (`blue_loans`, `blue_loans_events`, `blue_loans_lenders`) are created on first start.
4. In game, run `/loansadmin`. It opens a Lenders screen: pick **Add a lender** and choose a job from the list (for
   example `bank` or `state`; jobs that already have a Renewed-Banking account are listed first, with their balance).
   The name players see fills in from the job, and **Who runs the loan desk** lists the job's own grades. Switch on
   the **kinds of loan it gives** (Personal, Car, House, Business: a car dealer can give Car loans only), set the
   limits and save. A job with no bank account yet gets one when it is added.
   The screen also shows each lender's balance, money lent out and open loans, and closes or removes lenders.
5. Put money in that account. A lender with no money cannot pay out loans.

## How it works

**Players** use the **Loans** option on a bank teller (Renewed-Banking's teller peds):

- See their credit score, history and loans.
- Apply to a lender for an amount over a number of payments, with what it is for (only the kinds that lender gives)
  and a reason.
- Accept or decline an offer. Accepting pays the money into their bank.
- Pay early or pay off. Payments are also taken from their bank automatically.

**Bankers** (staff of the lender's job) get a **Loan desk** option on the same tellers:

- See each lender's balance, the applications with the applicant's credit score and history, and every open loan.
- Make an offer within the lender's limits (amount, flat interest %, number of payments, hours between payments)
  or decline. Nobody can make an offer on their own application.

Who counts as a banker: a boss grade (or a grade with `bankAuth` on Qbox), or any grade at or above the lowest grade
set for the lender in `/loansadmin`. Change it in `custom/server.lua`.

**Payments.** A payment comes due every so many hours (real time). While the borrower is online, money that is due
is taken from their bank as soon as it is there, including money that has just arrived.

**Missed payments.** If a payment stays unpaid for `graceHours` of the borrower's **online** time (24 by default),
it counts as missed: a late fee (`lateFeePercent` of one payment) is added and the credit score drops. Time offline
never counts against anyone. After `defaultAfter` misses (3) the loan **defaults**: the whole balance is due, and
any money that reaches their bank goes to it. A defaulted loan adds no more fees or misses. While the lender's account
is missing (Renewed-Banking stopped, account removed) nothing comes due and nobody misses a payment.

**Credit score**, 300 to 850, starts at 600 and is worked out from the history every time:

| | Points |
| --- | --- |
| Payment made in time | +5 |
| Loan paid off (never defaulted) | +20 |
| Missed payment | -30 |
| Default | -120 |

Bands: Poor (below 580), Fair, Good (670+), Very good (740+), Excellent (800+). All of this is in `config.lua`.

**Kinds of loan** are listed in `config.lua` (`purposes`): add or rename them there. Each lender gives only the kinds
switched on for it, and every loan records its kind, so other scripts can ask "does this person have a car loan?".

**Checks:** one open application per lender, at most `maxOpenLoans` running loans per person, a lender's lowest
credit score, nobody with a defaulted loan may borrow (`blockIfDefaulted`), offers and applications expire, the
lender must hold the money when the offer is made and again when it is accepted, and a double click never applies
or pays twice, and one application a minute per person.

## Exports (server)

`identifier` is the character's citizenid (Qbox/QBCore) or identifier (ESX).

```lua
local loans = exports.blue_loans

loans:GetCreditScore(identifier)          -- 645, 'Fair'
loans:GetCreditReport(identifier)         -- { score, band, onTime, paidOff, missed, defaults, debt, open }
loans:GetLoans(identifier, status?, purpose?) -- list, newest first; status: applied offered active defaulted paid declined cancelled expired
loans:GetLoan(id)                         -- each loan has purpose ('car') and purposeLabel ('Car')
loans:HasActiveLoan(identifier, lender?, purpose?) -- active or defaulted, optionally with one lender and/or of one kind
loans:HasOverdueLoan(identifier)          -- true/false, amount overdue
loans:HasDefaulted(identifier)
loans:IsLoanPaid(id)                      -- paid off
loans:HasPaidLoan(identifier, lender?, purpose?) -- has ever paid off a loan
loans:GetDebt(identifier)                 -- total still owed
loans:CanBorrow(identifier, lender, amount?, purpose?) -- true, or false and the reason
loans:GetDefaults(identifier)             -- { { id, lender, purpose, owed } }, for police or court screens

-- A dealership: only sell on finance to someone without a car loan running.
if loans:HasActiveLoan(citizenid, nil, 'car') then return end
loans:GetLenders()

-- Lenders, by Renewed-Banking job account. Changes answer { ok = true } or { ok = false, error = 'sentence' }.
loans:GetPurposes()                      -- { { id, label } }, the kinds of loan in config.lua
loans:GetLender(account)                  -- { account, label, maxAmount, maxRate, maxPayments, minScore, minGrade, purposes = { ids }, enabled }, or nil
loans:SetLender(account, values)          -- values in GetLender's fields, over its settings or the defaults; makes the job's account if it has none
loans:RemoveLender(account)               -- refuses while it has active or defaulted loans
```

Client: `exports.blue_loans:OpenLoans()` and `exports.blue_loans:OpenDesk()` open the screens from your own
script (a phone app, a command), with every check still on the server.

## Events (server)

Fired with `(loan, amount)`: `blue_loans:applied`, `offered`, `declined`, `cancelled`, `started`, `payment`,
`missed`, `defaulted`, `paid_off`, `cleared` (a defaulted loan paid in full), `expired`.

```lua
AddEventHandler('blue_loans:defaulted', function(loan, owed)
    -- repossess, flag, log...
end)
```

## Hooking it into your server

`custom/server.lua` is the one file meant for editing: who may run a loan desk, who is an admin, how players are
notified, and a hook called on every loan change (for Discord logs or a business log).
`Custom.canManage` gets a 4th argument, `desk`: true when the player opens the desk or acts on it, so you can check
where they are there without stopping new-application notices to bankers who are away.

## Tests

```sh
lua tests/rules_test.lua
lua tests/server_test.lua
# or, with Python: pip install lupa
python -c "import lupa.lua54 as l; [l.LuaRuntime().execute(open(f'tests/{t}_test.lua').read()) for t in ('rules', 'server')]"
```

Run from this folder.

## License

Source-Available No-Resale License — free to use on any FiveM server, modify, and share for free with attribution; **no reselling, paywalling, or paid re-distribution** (including Tebex / Cfx.re Asset Escrow). See [LICENSE](LICENSE).
