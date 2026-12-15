// Package comped is a library for sponsoring calls on gno.land.
//
// A project keeps its budget in its own realm and decides, with a Policy, who
// gets covered, for which calls, and how much. The Policy is an ordered list
// of Rules. Each Rule checks one thing and refuses with its own Code. The
// realm evaluates the rules in order and stops at the first refusal.
//
// The Ledger keeps the counters the rules need: per-identity spend in the
// current window and over its lifetime, the last covered call, open grants,
// strikes, the project's spend, and refusal counts by code. It holds no money.
//
// Two ways to pay are supported by the realms that use this package:
//
//   - Grant: the realm sends the user the exact fee and storage deposit for
//     one allowed call. The user then signs that call in their own wallet.
//   - Co-sign: the sponsor signs first in the same transaction, so it pays
//     the fee, and sends the storage deposit before the user's call.
//
// Projects can add their own checks by implementing Rule.
package comped
