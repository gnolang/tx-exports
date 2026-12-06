# Bounty Board on Gno.land

An on-chain bounty board written in Gno. Anyone can post a task with a GNOT reward, anyone else can submit their work, and the poster picks a winner who is paid straight from escrow. No middleman holds the money: the realm does.

Built for the Gnome Tavern Hackathon.

## How it works

1. **Post** a bounty with `CreateBounty(title, description)` and send GNOT with the call. The coins stay locked in the realm as the reward.
2. **Submit** work with `Submit(id, link)`: a link to a repo, a doc, a design, or a demo. Posters can't submit to their own bounties.
3. **Pay out** with `PickWinner(id, submissionIndex)`. The reward goes to that hunter and the bounty closes.
4. **Cancel** with `Cancel(id)` if nothing fits. The poster gets the reward back.

Only the poster can pick a winner or cancel, and a closed bounty takes no more submissions.

## Browse it

The realm renders itself as a page, so there's no separate frontend:

- `/r/emeraldpop15035/bounties` lists every bounty with its reward, status and submission count.
- `/r/emeraldpop15035/bounties:0` shows bounty 0 with its description and submissions.

## Try it

Live realm: `<add testnet link>`

Post a bounty (1 GNOT reward):

```
gnokey maketx call -pkgpath "gno.land/r/emeraldpop15035/bounties" \
  -func "CreateBounty" -args "Build a logo" -args "SVG, gnome themed" \
  -send "1000000ugnot" -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

Submit work:

```
gnokey maketx call -pkgpath "gno.land/r/emeraldpop15035/bounties" \
  -func "Submit" -args "0" -args "https://github.com/you/logo" \
  -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

## Tests

```
gno test ./...
```

The tests cover posting, the title and reward checks, submitting, the poster-only rules, payout to the right hunter, refunds on cancel, closed bounties, and the rendered pages. Payouts are stubbed in tests so they run without real coins.

## What's next

- Deadlines that auto-refund the poster
- Splitting a reward across several winners
- Hunter reputation from past wins
- Tags and search on the board

## Demo

Video: `<add link>`

## License

MIT
