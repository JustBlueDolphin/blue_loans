# Changelog

## Unreleased

- `/loansadmin` is now a full screen in the bank's style instead of ox_lib dialogs: lender list with balance,
  money lent out and open loans, plus an edit form that checks values as you type.
- Adding a lender: pick a job from a list, the name fills in, and the loan desk grade is picked from the job's own
  grades. A job with no Renewed-Banking account gets one when it is added.
- Kinds of loan (Personal, Car, House, Business, set in `config.lua`). Each lender gives only the kinds switched on in
  `/loansadmin`; players pick one when applying. `GetLoans`, `HasActiveLoan`, `HasPaidLoan` and `CanBorrow` take an
  optional purpose. Existing tables get the new columns on start; existing lenders give every kind.

## 0.1.0 (2026-11-26)

- First version: lenders set in `/loansadmin`, applications and offers at bank tellers, loans paid from and
  repaid into Renewed-Banking business accounts, automatic payments, late fees, defaults, credit scores, and
  server exports and events for other resources. Qbox, QBCore and ESX.
