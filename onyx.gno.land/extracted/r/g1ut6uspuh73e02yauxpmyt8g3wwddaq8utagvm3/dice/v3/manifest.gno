package dice

/*
# Dice: ownership and asset manifest

What someone who buys the dice game on Nile receives, and what they do not. Test
tokens only. "chain" means anyone can check it on chain; "declared" means only the
seller says so.

```json
{
  "schema": "nile/manifest/v1",
  "name": "Dice",
  "summary": "A dice game with a bankroll. Players bet that a roll from 0 to 99 lands below their target. Test tokens only.",
  "category": "games",
  "chain": "onyx-1",
  "path": "gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/dice/v3",
  "written": "2026-12-22",
  "upgradeable": {
    "level": "partially",
    "controlledBy": "The deed's owner or operator",
    "covers": "The payout table, within 90% to 100% of fair odds, offered as plain data by a realm in any namespace. The game's code, limits, state and path can never change."
  },
  "components": [
    {
      "kind": "permissions",
      "name": "Control of the game",
      "controller": "The deed's owner in gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2",
      "transferable": "yes",
      "authorizedBy": "The owner, by consigning the deed",
      "evidence": "deeds.Owner(path)",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "Opening and ending rounds, withdrawing the free bankroll, choosing the payout table, appointing an operator, selling the game again",
      "excluded": "Nothing: the seller keeps no function"
    },
    {
      "kind": "treasury",
      "name": "Bankroll in ugnot",
      "controller": "The deed's owner, for the part not reserved for open bets",
      "transferable": "yes",
      "authorizedBy": "Moves with the deed",
      "evidence": "The balance of the game's address, and dice.NetTreasury()",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "The right to withdraw dice.NetTreasury()",
      "excluded": "Coins reserved for open bets, until those bets are settled"
    },
    {
      "kind": "realm",
      "name": "The dice realm",
      "controller": "Nobody: its code is immutable and gnomod.toml does not say private",
      "transferable": "no",
      "authorizedBy": "Not possible",
      "evidence": "The package's files on chain",
      "basis": "chain",
      "thirdPartyApproval": "Not possible",
      "buyerReceives": "A game that keeps running at the same path",
      "excluded": "The path and its namespace, which stay with Cosmic Bull"
    },
    {
      "kind": "package",
      "name": "dice/rules/v3, a payout table",
      "controller": "Nobody: immutable",
      "transferable": "no",
      "authorizedBy": "Not needed",
      "evidence": "The package's files on chain",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "Free use, like anyone",
      "excluded": "Exclusivity"
    },
    {
      "kind": "source-code",
      "name": "Source code",
      "controller": "Cosmic Bull",
      "transferable": "no",
      "authorizedBy": "Cosmic Bull",
      "evidence": "Readable on chain, which shows the code but not who holds rights in it",
      "basis": "declared",
      "thirdPartyApproval": "Not offered",
      "buyerReceives": "Nothing beyond what everyone can read. No licence is granted by this sale",
      "excluded": "The repository, tests and any right to republish"
    },
    {
      "kind": "intellectual-property",
      "name": "Copyright and brand",
      "controller": "Cosmic Bull",
      "transferable": "no",
      "authorizedBy": "Cosmic Bull",
      "evidence": "None offered",
      "basis": "declared",
      "thirdPartyApproval": "Not offered",
      "buyerReceives": "Nothing",
      "excluded": "Copyright, and the names Cosmic Bull and Nile"
    },
    {
      "kind": "frontend",
      "name": "Dice page on the Nile website",
      "controller": "Cosmic Bull",
      "transferable": "no",
      "authorizedBy": "Cosmic Bull",
      "evidence": "None offered",
      "basis": "declared",
      "thirdPartyApproval": "Not offered",
      "buyerReceives": "Nothing guaranteed. The game works without it, through any wallet or gnoweb",
      "excluded": "The page, its hosting and its domain"
    },
    {
      "kind": "revenue",
      "name": "House edge",
      "controller": "The deed's owner",
      "transferable": "yes",
      "authorizedBy": "Moves with the deed",
      "evidence": "dice.Staked() and dice.Paid()",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "Whatever the bankroll gains or loses from then on. Whoever settles a bet also receives its storage deposit, which the player paid",
      "excluded": "Any promise that it gains"
    },
    {
      "kind": "dependency",
      "name": "deeds/v2, p/coinio, p/nt/avl/v0",
      "controller": "Nobody: immutable packages",
      "transferable": "no",
      "authorizedBy": "Not needed",
      "evidence": "The game's imports on chain",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "Continued use",
      "excluded": "Any change to them. Not independently audited"
    },
    {
      "kind": "service",
      "name": "Operating the house",
      "controller": "Whoever opens rounds",
      "transferable": "yes",
      "authorizedBy": "Moves with the deed",
      "evidence": "No server is involved",
      "basis": "declared",
      "thirdPartyApproval": "None",
      "buyerReceives": "The duty to reveal each secret in time; a missed round pays every bet",
      "excluded": "The seller's secrets. No new bet can use them, but a round from before the sale can only be revealed with them: if the seller keeps one back, every bet of that round is paid as a win, out of what was reserved. Once the game is locked the seller can reveal and settle such rounds, in a later transaction than the lock, so ask for dice.Unsettled() to be 0 before you buy"
    }
  ],
  "treasury": {
    "denom": "ugnot",
    "address": "g1hrnc3j3n09xwv097pugr8676cec4ejvwhfajne",
    "netFunction": "dice.NetTreasury()",
    "operationallyRequired": "Yes. The bankroll limits the bets the game can accept; withdraw it all and hardly any bet can be taken.",
    "withdrawalRestrictions": "Only what is not reserved for open bets, and not while a round takes bets or the game is for sale."
  },
  "liabilities": [
    "The full payout of every unsettled bet, reported by dice.Reserved() and to deeds."
  ],
  "relationships": "Cosmic Bull wrote this game, wrote and runs Nile, is the first seller, and is Nile's first verifier. These are the same party.",
  "restrictions": [
    "Test tokens only. Running it with real money needs legal advice on gambling.",
    "The game does not accept bets while it is for sale. Putting it up for sale ends an open round."
  ]
}
```
*/
