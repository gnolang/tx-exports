# Demo video script — BallotBox (target: 2–3 minutes)

The hackathon requires a demo video of the working project
("documentation and demo" is 20% of the score). Record the terminal
and the browser; narrate or caption each step.

## Shot list

1. **(0:00) Title + problem.** "Every community argues in chat and the
   result scrolls away. BallotBox puts the vote on-chain: one address,
   one vote, public forever — no server, no frontend."
2. **(0:20) The code.** Show `ballotbox.gno` briefly: the `Poll`
   struct, the one-vote rule (`voters` map), creator-only management.
3. **(0:40) Tests.** Run `gno test -v .` — all 7 tests green,
   including "second vote panics" and "non-creator cannot close".
4. **(1:10) Local devnet / testnet.** Start `gnodev` (or show the
   testnet deployment tx) and deploy the realm with
   `gnokey maketx addpkg`.
5. **(1:30) Use it.** From the CLI: `CreatePoll`, `AddOption` ×3,
   then `Vote` from two different keys.
6. **(2:00) The payoff.** Open the realm in gnoweb in a browser: the
   board lists the poll; the poll page shows live results with bars —
   rendered by the chain itself, readable by anyone with no wallet.
7. **(2:30) Close.** `ClosePoll`, refresh the page: status flips to
   closed, result frozen. One line: "BallotBox — polls the tavern can
   trust, because nobody can vote twice."

## Recording checklist

- [ ] Testnet account funded (Onyx faucet — hCaptcha, human step)
- [ ] Realm deployed; gnoweb URL copied
- [ ] Two funded keys ready for the two votes
- [ ] Terminal font large; browser zoom ~125%
- [ ] Upload (YouTube unlisted is fine) and paste the link into the
      DoraHacks submission and this repo's README
