# Changelog

## 0.2.1 (2026-12-26)

Repairs to the money side: no new settings. One database index is added on start (MariaDB only, skipped on MySQL).

- **Payouts**
  - A payout the database refuses is undone on both sides, with a line for it on the lender's statement.
  - The undo never takes money from another character who joined on the same server id, and a payout that was already spent stays a loan that is owed.
  - A database that gives no answer no longer locks the player out of loans until a restart: after 10 seconds it counts as failed.
- **Payments**
  - When the lender's account cannot take a payment, the borrower gets the money back and nothing is marked as paid.
  - A payment is saved before notices and hooks run, so an error in `Custom.notify` or `Custom.onLoan` can no longer leave it unsaved. The same goes for missed payments and defaults.
- **Saving**: one save per loan at a time with the newest state last, and a failed save is tried again every 5 seconds.
- Deleting a character closes their open loans, so the lender can be removed (Qbox, `qbx_core` 1.24.1 and newer).
- New tests: `tests/server_test.lua` runs the money side on a fake server.

## 0.2.0 (2026-12-08)

- `/loansadmin` is now a full screen in the bank's style instead of ox_lib dialogs: lender list with balance,
  money lent out and open loans, plus an edit form that checks values as you type.
- Adding a lender: pick a job from a list, the name fills in, and the loan desk grade is picked from the job's own
  grades. A job with no Renewed-Banking account gets one when it is added.
- Kinds of loan (Personal, Car, House, Business, set in `config.lua`). Each lender gives only the kinds switched on in
  `/loansadmin`; players pick one when applying. `GetLoans`, `HasActiveLoan`, `HasPaidLoan` and `CanBorrow` take an
  optional purpose. Existing tables get the new columns on start; existing lenders give every kind.
- Lender exports: `GetLender`, `SetLender` and `RemoveLender`, with the same checks as `/loansadmin`.
- `GetPurposes` export: the kinds of loan from `config.lua`, as `{ { id, label } }`.
- `Custom.canManage` gets `desk` (true for desk actions, false for notices and the teller option), to check where
  the player is.
- GitHub release version checking via `lib.versionCheck('JustBlueDolphin/blue_loans')` (`Config.versionCheck`).

## 0.1.0 (2026-11-26)

- First version: lenders set in `/loansadmin`, applications and offers at bank tellers, loans paid from and
  repaid into Renewed-Banking business accounts, automatic payments, late fees, defaults, credit scores, and
  server exports and events for other resources. Qbox, QBCore and ESX.
