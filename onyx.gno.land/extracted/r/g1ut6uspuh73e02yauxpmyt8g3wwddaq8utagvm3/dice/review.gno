package dice

/*
# Transferability review: dice

**Rating: partially transferable.** Written 2026-12-22 by Cosmic Bull, Nile's first
verifier.

> **Conflict of interest.** Cosmic Bull also wrote this game, runs Nile and is the
> first seller. This is a self-review, not an independent audit. Weigh it accordingly.

## What was reviewed

| File | SHA-256 |
|---|---|
| dice.gno | 306328dd5770d620098436c86efe70949c3a42af1199d7f2b2459d6f66c7a13e |
| deeds.gno, which records the owner | 4006ef266906338c3b5e897e8aec4a1f4d9847a642814859f4701af587e5bbf0 |

If the files on chain have other hashes, this review does not apply to them. The chain
adds its own lines to gnomod.toml, so that file has no fixed hash: read it, and do not
buy if it says private = true.

## What was found

- Every privileged function (OpenRound, Withdraw, AcceptRules, RevertRules) asks deeds
  whether the caller may operate the game. There is no other administrator.
- gnomod.toml does not say private, so nobody can replace the code.
- Coins leave in two ways only: a settled win to its player, and Withdraw to the deed's
  owner, limited to what is not reserved.
- While the game is for sale, bets, withdrawals and changes of rules are refused. Old
  bets still settle, and the net treasury cannot fall.
- After a sale the seller's operator, proposals and rounds stop counting. The payout
  table in force stays, is readable with LivePayouts, and can be reverted.

## Why "partially"

Control and the bankroll move. These stay with Cosmic Bull: the path and namespace, the
copyright and brand, the source repository, and the page on the Nile website. The buyer
receives no licence.

## What a buyer should know

- NetTreasury, not the gross balance, is what can be withdrawn.
- The buyer must open rounds and reveal each secret in time. A missed round pays every
  bet as a win.
- The tests ran on Gno v1.9.0, including a full sale on a local node. Randomness was
  checked against the published formula, not tested statistically.
- Test tokens only.
*/
