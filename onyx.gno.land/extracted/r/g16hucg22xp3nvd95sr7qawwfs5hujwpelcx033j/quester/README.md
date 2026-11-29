# Quester Streak

A daily check-in streak game. One season at a time. Check in every day to keep your streak alive and earn a spin, spin for GNOT prizes from the pot, play rock paper scissors for bonus points and tickets, invite friends, win a share of the pot.

Quester Streak is the renamed v2. It adds a daily check-in with a spin economy and a rock paper scissors game. v1 lives at `gno.land/r/.../survivor` and the first v2 deploy at `gno.land/r/.../survivor2`, both untouched. Realms are immutable, so Quester Streak deploys as a new realm at `gno.land/r/.../quester`.

## How it works

A season lasts a set number of days. The creator seeds the pot when creating it.

Stake is soft. Staking 10 GNOT gives a points boost and a bonus ticket. The stake is never lost or slashed. Unstake any time for a full refund. Missing a day only resets your streak.

Check in once per day. Each check-in pays 100 points, times 1 + 0.1 per streak day, capped at 2x, and grants 1 spin credit. So a day 1 check-in pays 110 points. The check-in owns the streak and the base points.

Spin spends 1 spin credit if you have one, otherwise it costs exactly 5 GNOT, sent with the call, which goes into the season pot. A free spin must send nothing. No credit and no exact 5 GNOT means no spin. Spinning never spends a raffle ticket. A spin pays a GNOT prize from the season pot, or nothing, which means not lucky. Prizes are multiples of 10 GNOT: 30 GNOT at about 1 percent, 20 GNOT at about 5 percent, 10 GNOT at about 10 percent, empty the rest, about 84 percent. Expected payout is about 2.3 GNOT per spin. The prize never exceeds the pot: if the pot cannot cover the drawn prize, the spin pays 0 instead. That means the pot must be seeded well above 30 GNOT for prizes to ever pay, 100 GNOT is a good size.

Play rock paper scissors once per day, a second daily game. It does not touch the streak and pays no base points. It pays only the win/draw bonus: +30 on a win, +10 on a draw, +0 on a loss, and grants 1 raffle ticket on a win.

The chain's pick comes from the block height. Your choice is 0 rock, 1 paper, 2 scissors. `PlayRPS` returns the chain pick and the outcome: 1 win, 0 draw, -1 loss.

Invite friends: pass a referrer address when you stake. It is set once, at first stake. A referrer earns 10 percent of your points, rounded down, as bonus points.

When the season ends, anyone can call EndSeason. Winners are drawn from the tickets and split the remaining pot equally. Up to 3 winners.

## Time

Time is block height. One day is 100 blocks. At about 5 seconds per block, that is about 8 minutes. Demo tuning, so a full season runs inside one session. A 7 day season is 700 blocks.

## Randomness

The RPS pick, the spin, and the draw are seeded by block height. Height is public, so all of it is predictable. Fine for a testnet demo. Not for real money.

One detail: the spin draw reads the high bits of the generator. The low bits of this LCG are badly distributed.

## API

- `CreateSeason(name string, days int)`. send the pot with the call, returns the season id.
- `Stake(seasonID int, referrer address)`. send exactly 10 GNOT with the call. Pass an empty address for no referrer.
- `Unstake(seasonID int)`. full refund of the 10 GNOT.
- `CheckIn(seasonID int)`. once per day. Advances the streak, pays base points, grants 1 spin credit.
- `Spin(seasonID int)`. spends 1 spin credit, otherwise exactly 5 GNOT sent with the call, which goes into the pot. Never spends a ticket. Returns the GNOT prize in ugnot, or 0 for empty.
- `PlayRPS(seasonID int, choice int)`. once per day, choice 0 rock, 1 paper, 2 scissors. Pays only the win/draw bonus and 1 ticket on a win. Returns the chain pick (0 rock, 1 paper, 2 scissors) and the outcome (1 win, 0 draw, -1 loss). Any other choice panics.
- `EndSeason(seasonID int)`. after the season end height.
- `GetSeason(seasonID int)`, `GetPlayer(seasonID int, user address)`, `LeaderboardPoints(seasonID int)`, `LeaderboardStreaks(seasonID int)`, `LatestSeasonID()`
- `Render(path string)`. season status, leaderboards, and your stats when called with your address as the path.

`GetPlayer` also returns the referrer, the last chain pick, the last outcome, the spin credits, and the last spin prize. Last chain pick is -1 when the player never played. Last outcome is -2 when the player never played. Last spin prize is -1 when the player never spun.

## Run the tests

`gno test` resolves imports from a local checkout, so run from a copy inside it:

```sh
cp -r realm2 /path/to/gno/examples/gno.land/r/quester
cd /path/to/gno/examples/gno.land/r/quester
gno test -v .
```

Running `gno test` directly in `realm2/` does not work. It tries to fetch deps from the mainnet RPC. That is a tooling quirk, not a code problem. Delete the copy after.

Current result: 32 unit tests plus 1 filetest, all passing. The filetest runs the full flow: create a 2 day season with a 100,000,000 ugnot pot, stake with a referrer, play rock paper scissors and check in on day 0 and day 1, spin once for a 10 GNOT prize on a free credit, pay 5 GNOT for an extra empty spin, unstake and re-stake, end the season, 1 winner takes the remaining 95,000,000 ugnot pot.

## Deploy to testnet

Testnet only. Chain id `onyx-1`. Get test GNOT at faucet.gno.land. The deploy key needs a faucet top-up first: the last deploy cost 71 GNOT in gas-wanted based fees alone, and the balance is only 9.92 GNOT.

```sh
gnokey maketx addpkg -pkgpath "gno.land/r/<DEPLOYER>/quester" \
  -pkgdir . -gas-fee 71000000ugnot -gas-wanted 71000000 \
  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 survivor-deploy
```

`gnokey` cannot reach the Onyx RPC directly from some machines. See DEPLOY-NOTES.md for the local CONNECT shim workaround. Call the realm with `-simulate skip`: the node panics simulating a `MsgCall` against this realm, but the real call works.

## Files

- `quester.gno` is the realm.
- `quester_test.gno` has the unit tests.
- `filetests/` has an end to end test that runs the real flow.
