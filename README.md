# vanta-banking

Banking for [Vanta Core](https://github.com/Vanta-Core-FiveM/vanta-core). Forked from qb-banking and largely rewritten.

- **Branches and ATMs:** the full bank is at a branch. ATMs only take cash in and out, and need a bank card
  and its PIN.
- **Accounts:** checking (your normal bank money), savings that earn interest, shared accounts, and an
  account for each job and gang. Close an account and what's left goes to checking.
- **Business roles:** each member of a shared or business account is **view**, **deposit**, **withdraw**
  or **manage**, with an optional daily limit. The job boss manages the job's account.
- **Cards:** order cards at a branch (a fee) with a 4 digit PIN. Three wrong PINs freeze the card. Freeze,
  unfreeze or change the PIN later. A stolen card is no use without the PIN.
- **Invoices and fines:** `/invoice [id] [amount] [reason]` for billing jobs, `/fine [id] [amount] [reason]`
  for police. The money goes to the job's account. Unpaid after `DueHours`, a late fee is added once.
- **Loans and credit score:** how much you can borrow and the interest depend on your score. Payments are
  taken from checking automatically, online or not. Paying on time raises your score. Missing payments adds
  a fee and lowers it, and enough missed payments in a row defaults the loan.
- **Statements:** every change to every account, with who made it. That includes money other resources
  add to or take from checking.
- **Phone banking:** with [vanta-phone](https://github.com/Vanta-Core-FiveM/vanta-phone), the Bank app shows
  your accounts and statements, sends money, pays bills, freezes cards and repays loans. You can't deposit,
  withdraw, open accounts, order cards or borrow from a phone.
- `/givecash [id] [amount]` to someone next to you.

The bank and ATM screens use the Vanta UI.

## Requirements

- [vanta-core](https://github.com/Vanta-Core-FiveM/vanta-core) and [oxmysql](https://github.com/overextended/oxmysql)
- [vanta-inventory](https://github.com/Vanta-Core-FiveM/vanta-inventory) (or qb-inventory), for bank cards

### Optional

- [vanta-target](https://github.com/Vanta-Core-FiveM/vanta-target): branches and ATMs use target. Without it,
  or with `setr UseTarget false`, they use [E] prompts
- [vanta-phone](https://github.com/Vanta-Core-FiveM/vanta-phone): phone banking

## Installation

Put this folder in your `resources` directory and add, after `vanta-core` and your inventory:

```cfg
ensure vanta-banking
```

The tables are created on first start (`schema.sql`). It also answers to the `qb-banking` name.

Settings are in `config.lua`: branches, ATM fee and daily limit, card fee, savings interest, which jobs can
bill or fine, late fees, loan tiers and the credit score rules.

### For other resources

The qb-banking exports still work: `AddMoney(account, amount, reason)`, `RemoveMoney(account, amount, reason)`
(it won't overdraw), `GetAccount(name)`, `GetAccountBalance(name)`, `CreateJobAccount`, `CreateGangAccount`.

New ones:

```lua
-- bill someone (money goes to the job's account when they pay)
exports['vanta-banking']:CreateInvoice({ kind = 'invoice', senderType = 'job', sender = 'mechanic',
    senderName = 'LS Customs', recipient = citizenid, amount = 500, reason = 'Repairs' })

-- the last statements of a player's checking account
exports['vanta-banking']:GetStatements(source, 20)
```

## Security

The server decides everything. The bank page only asks.

- Every action checks the player's role on that account and the member's daily limit. Branch actions
  check that you're at a branch, so the bank can't be opened from anywhere.
- Money leaves an account with one database update that only succeeds when the balance covers it, so the
  same money can't be spent twice by sending requests at once. A move that can't finish is refunded.
- PINs are stored salted and hashed. The card item only carries the card's id.
- A bill is marked as being paid before the money moves, so it can't be paid twice. You can only pay your
  own bills.
- Billing and fines check the job, duty, distance and maximum amount.
- Requests are rate limited and every amount is checked (whole numbers, above zero).

**Known limit:** the ATM's distance isn't checked on the server, because ATMs are map props the server
doesn't know about. An ATM still needs your card and PIN, and only moves cash in and out of that card's
account, within its daily limit.

### Changes from qb-banking

- Anyone could withdraw from or transfer out of a shared account. Now only members with the right role can.
- The boss of any job could use any job's account. Now it's only their own job's.
- Closing an account deleted the money in it. Now it goes to checking.
- The PIN was stored in plain text on the card item. Now it's hashed in the database.
- The bank could be opened from anywhere by triggering the client event.
- Removed `CreateBankStatement` (any resource or client could write fake statements). The export is kept
  but does nothing. Statements are written by the bank itself.

## Testing

```sh
lua tools/test_server.lua
```

Runs the server code against fake natives and a fake database (69 checks: branch only, deposits and
withdrawals, account roles and limits, job accounts, transfers, double spending, closing accounts, cards
and PINs, ATM limits, invoices and fines, late fees, loans, missed payments, savings interest, the
qb-banking exports, phone limits and `/givecash`).

## Credits

Based on qb-banking by the QBCore Framework team and contributors; their history is kept in this repository's git log.

## License

    vanta-banking
    Copyright (C) 2026 Vanta Core contributors

    Based on qb-banking, QBCore Framework
    Copyright (C) 2021 Joshua Eger

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program.  If not, see <https://www.gnu.org/licenses/>
