package dice

/*
# Transferability review: dice, version 2

**Rating: partially transferable.** Written 2026-12-22 by Cosmic Bull, Nile's first
verifier.

> **Conflict of interest.** Cosmic Bull also wrote this game, runs Nile and is the
> first seller. This is a self-review, not an independent audit. Weigh it accordingly.

## What was reviewed

| File | SHA-256 |
|---|---|
| dice.gno | dc6403f9a8cb29639b33db4af22050e014c0f33a055a4090c2f3b51a427133e4 |
| deeds.gno, which records the owner | a33dcbed5e1c364f48ec308c5db1039adeee8fc1638cf5444997722b9f375e55 |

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
- What the game owes is reported to deeds after every change, so the marketplace
  compares the buyer's minimum with the free treasury.
- While a round takes bets, nothing can be withdrawn and the payouts cannot change.

## Why "partially"

Control and the bankroll move. These stay with Cosmic Bull: the path and namespace, the
copyright and brand, the source repository, and the page on the Nile website. The buyer
receives no licence.

## What a buyer should know

- NetTreasury, not the gross balance, is what can be withdrawn.
- Rounds from before the sale can only be opened with the seller's secret. If the
  seller stays silent, all their bets are paid as wins, out of what was reserved. Buy
  when Unsettled is 0 to avoid this.
- The buyer must open rounds and reveal each secret in time. A missed round pays every
  bet as a win.
- Version 1 had faults that this version corrects. They were found by AI reviewers
  working for Cosmic Bull, who also read this version. No independent audit exists.
- The tests ran on Gno v1.9.0, including a full sale on a local node. Randomness was
  checked against the published formula, not tested statistically.
- Test tokens only.
*/
