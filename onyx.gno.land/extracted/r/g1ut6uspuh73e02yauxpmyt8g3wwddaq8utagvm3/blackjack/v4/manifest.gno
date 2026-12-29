package blackjack

/*
# Blackjack: ownership and asset manifest

What someone who buys the blackjack table on Nile receives, and what they do not. Test
tokens only. "chain" means anyone can check it on chain; "declared" means only the
seller says so.

```json
{
  "schema": "nile/manifest/v1",
  "name": "Blackjack",
  "summary": "A blackjack table with a bankroll that runs by itself. Public random numbers deal the cards about a minute after each move, and the contract plays the dealer and pays. Nobody runs a program for it. Test tokens only.",
  "category": "games",
  "chain": "onyx-1",
  "path": "gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/blackjack/v4",
  "written": "2026-12-29",
  "upgradeable": {
    "level": "no",
    "controlledBy": "Nobody",
    "covers": "The owner can choose the number of decks, whether the dealer takes a card on a soft 17, the smallest bet and a floor for the bankroll, and can open and close the table. The game's code, payouts, limits, state and path can never change."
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
      "buyerReceives": "Opening and closing the table, withdrawing the free bankroll, choosing the terms, naming an operator, selling the game again",
      "excluded": "Nothing: the seller keeps no function"
    },
    {
      "kind": "treasury",
      "name": "Bankroll in ugnot",
      "controller": "The deed's owner, for the part not set aside for what is on the table",
      "transferable": "yes",
      "authorizedBy": "Moves with the deed",
      "evidence": "The balance of the game's address, and blackjack.NetTreasury()",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "The right to withdraw blackjack.NetTreasury(). It moves while people play, also during the sale. Name the least you accept when you buy: below it the purchase is refused",
      "excluded": "Coins set aside for the hands on the table: the players' stakes and the most that they can win"
    },
    {
      "kind": "realm",
      "name": "The blackjack realm",
      "controller": "Nobody: its code is immutable and gnomod.toml does not say private",
      "transferable": "no",
      "authorizedBy": "Not possible",
      "evidence": "The package's files on chain",
      "basis": "chain",
      "thirdPartyApproval": "Not possible",
      "buyerReceives": "A game that keeps running at the same path, by itself, also in the moment of the sale",
      "excluded": "The path and its namespace, which stay with Cosmic Bull"
    },
    {
      "kind": "source-code",
      "name": "Source code of the game",
      "controller": "Cosmic Bull",
      "transferable": "no",
      "authorizedBy": "Cosmic Bull",
      "evidence": "The game is readable on chain, which shows the code but not who holds rights in it",
      "basis": "declared",
      "thirdPartyApproval": "Not offered",
      "buyerReceives": "Nothing beyond what everyone can read, and nothing more is needed: there is no program besides the contract. No licence is granted by this sale",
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
      "name": "Blackjack page on the Nile website",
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
      "evidence": "blackjack.Staked() and blackjack.Paid()",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "Whatever the bankroll gains or loses from then on",
      "excluded": "Any promise that it gains"
    },
    {
      "kind": "dependency",
      "name": "deeds/v2, p/blackjack, p/cards, p/coinio, and drand/v0, which checks the public random numbers",
      "controller": "Nobody: immutable packages. drand/v0 was published by somebody else",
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
      "name": "The public random numbers",
      "controller": "drand's network evmnet, run together by independent organisations",
      "transferable": "no",
      "authorizedBy": "Not needed",
      "evidence": "The contract checks the signature of every number; blackjack.JSON() says how new the newest one is",
      "basis": "chain",
      "thirdPartyApproval": "None",
      "buyerReceives": "Nothing to run and nothing to pay. Whoever plays or settles brings the number, and pays the network's fee for it",
      "excluded": "Any promise that the numbers keep coming. If they stop, the table takes no new bets, and those of the last hour are lost to their players after 30 days"
    }
  ],
  "treasury": {
    "denom": "ugnot",
    "address": "g1uzhtmyj8k4a7p2j0nz84ys04ng7au29scmykhf",
    "netFunction": "blackjack.NetTreasury()",
    "operationallyRequired": "Yes. The bankroll limits the bets the game can accept: one hand may win a twenty-fifth of it. Below 10 GNOT the table takes no bet at the usual smallest bet of 0.1 GNOT.",
    "withdrawalRestrictions": "Only what is not set aside for the hands on the table, and nothing while the game is for sale."
  },
  "liabilities": [
    "The stakes of everybody at the table and the most that they can win, reported by blackjack.Reserved() and to deeds."
  ],
  "relationships": "Cosmic Bull wrote this game, wrote and runs Nile, is the first seller, and is Nile's first verifier. These are the same party.",
  "restrictions": [
    "Test tokens only. Running it with real money needs legal advice on gambling.",
    "While it is for sale the owner cannot withdraw or change any term. They can open and close the table. It keeps the terms, the floor and the state it had when it is sold.",
    "When the whole network has stood still, as it does for an upgrade, somebody may know the next cards in its first moments. Each such block can cost up to a twenty-fifth of the bankroll in new hands, and with moves on hands already on the table up to what was set aside for them, at most about a quarter in all. The owner can close the table well before an upgrade that has been announced, and wait until its hands are over."
  ]
}
```
*/
