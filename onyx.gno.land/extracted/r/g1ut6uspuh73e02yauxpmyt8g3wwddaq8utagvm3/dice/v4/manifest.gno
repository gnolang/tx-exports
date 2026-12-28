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
  "summary": "A dice game with a bankroll. Players bet that a roll from 0 to 99 lands below their target, and get the result within seconds. It can be played while it is for sale. Test tokens only.",
  "category": "games",
  "chain": "onyx-1",
  "path": "gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/dice/v4",
  "written": "2026-12-28",
  "upgradeable": {
    "level": "no",
    "controlledBy": "Nobody",
    "covers": "The owner can choose the smallest bet, what the odds give back, from 96% to 100%, a fee for the player and a floor for the bankroll. The game's code, limits, state and path can never change."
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
      "buyerReceives": "Opening and closing the table, withdrawing the free bankroll, choosing the terms, appointing the address of the house's program, selling the game again",
      "excluded": "Nothing: the seller keeps no function"
    },
    {
      "kind": "treasury",
      "name": "Bankroll in ugnot",
      "controller": "The deed's owner, for the part not set aside for seats",
      "transferable": "yes",
      "authorizedBy": "Moves with the deed",
      "evidence": "The balance of the game's address, and dice.NetTreasury()",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "The right to withdraw dice.NetTreasury(). It moves while people play, also during the sale, and the seller knows the house's numbers and could win from their own table until you buy. Name the least you accept when you buy: below it the purchase is refused",
      "excluded": "Coins set aside for seats. They pay the last bets of those who sit there. Expect none of it: the seller can win it"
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
      "kind": "source-code",
      "name": "Source code of the game and of the house's program",
      "controller": "Cosmic Bull",
      "transferable": "no",
      "authorizedBy": "Cosmic Bull",
      "evidence": "The game is readable on chain, which shows the code but not who holds rights in it",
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
      "excluded": "Copyright, and the names Cosmic Bull, Casino Roll and Nile"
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
      "buyerReceives": "Whatever the bankroll gains or loses from then on",
      "excluded": "Any promise that it gains"
    },
    {
      "kind": "dependency",
      "name": "deeds/v2, p/cards, p/coinio",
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
      "name": "Running the house",
      "controller": "Whoever opened the table",
      "transferable": "yes",
      "authorizedBy": "Moves with the deed",
      "evidence": "dice.JSON() names who opened it",
      "basis": "declared",
      "thirdPartyApproval": "None",
      "buyerReceives": "The duty to run a program that accepts players and answers each bet within 200 blocks: a bet nobody answers is paid as won. Nobody can play without it. Its transactions cost about 0.02 GNOT for each answer",
      "excluded": "The seller's secret numbers and their program. You need a secret of your own. The seller's program should answer the last bets of the seats it accepted; if it does not, they are paid as won, out of what was set aside"
    }
  ],
  "treasury": {
    "denom": "ugnot",
    "address": "g1ql4h6c5sdlk897sf3gjdf0yx4vsx3gsp8g5ksq",
    "netFunction": "dice.NetTreasury()",
    "operationallyRequired": "Yes. The bankroll limits the bets the game can accept: one bet may win a fortieth of it. Below 40 GNOT nobody can sit down with the usual smallest bet of 1 GNOT.",
    "withdrawalRestrictions": "Only what is not set aside for seats, and nothing while the game is for sale."
  },
  "liabilities": [
    "The bonds, stakes and fees of everybody at the table, and the most their next or waiting bet can win, reported by dice.Reserved() and to deeds."
  ],
  "relationships": "Cosmic Bull wrote this game, wrote and runs Nile, is the first seller, and is Nile's first verifier. These are the same party.",
  "restrictions": [
    "Test tokens only. Running it with real money needs legal advice on gambling.",
    "While it is for sale the owner cannot withdraw or change any term. They can open and close the table."
  ]
}
```
*/
