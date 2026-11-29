# Streak Survivor

A daily check-in survivor game. One season at a time. Check in every day, keep your streak alive, win a share of the pot.

## How it works

A season lasts a set number of days. The creator seeds the pot when creating it.

Stake is soft. Staking 10 GNOT gives a points boost and a bonus ticket. The stake is never lost or slashed. Unstake any time for a full refund. Missing a day only resets your streak.

Check in once per day. Each check-in pays 100 points, times 1 + 0.1 per streak day, capped at 2x. So day 1 pays 110, day 10 and up pays 200. Each check-in gives 1 raffle ticket, plus 1 more if you are staked.

When the season ends, anyone can call EndSeason. Winners are drawn from the tickets and split the pot equally. Up to 3 winners.

## Time

Time is block height. One day is 100 blocks. At about 5 seconds per block, that is about 8 minutes. Demo tuning, so a full season runs inside one session. A 7 day season is 700 blocks.

## Draw

The draw is seeded by the block height at EndSeason. Height is public, so the draw is predictable. Fine for a testnet demo. Not for real money.

## API

- `CreateSeason(name string, days int)`. send the pot with the call, returns the season id.
- `Stake(seasonID int)`. send exactly 10 GNOT with the call.
- `Unstake(seasonID int)`. full refund of the 10 GNOT.
- `CheckIn(seasonID int)`. once per day.
- `EndSeason(seasonID int)`. after the season end height.
- `GetSeason(seasonID int)`, `GetPlayer(seasonID int, user address)`, `LeaderboardPoints(seasonID int)`, `LeaderboardStreaks(seasonID int)`, `LatestSeasonID()`
- `Render(path string)`. season status, leaderboards, and your stats when called with your address as the path.

## Run the tests

`gno test` resolves imports from a local checkout, so run from a copy inside it:

```sh
cp -r realm /path/to/gno/examples/gno.land/r/survivor
cd /path/to/gno/examples/gno.land/r/survivor
gno test -v .
```

Running `gno test` directly in `realm/` does not work. It tries to fetch deps from the mainnet RPC. That is a tooling quirk, not a code problem. Delete the copy after.

Current result: 13 unit tests plus 1 filetest, all passing. The filetest runs the full flow: create a 2 day season with a 5,000,000 ugnot pot, stake, check in on day 0 and day 1, unstake and re-stake, end the season, 2 winners split the pot.

## Deploy to testnet

Testnet only. Chain id `onyx-1`. Get test GNOT at faucet.gno.land.

```sh
gnokey maketx addpkg -pkgpath "gno.land/r/<DEPLOYER>/survivor" \
  -pkgdir . -gas-fee 30000000ugnot -gas-wanted 30000000 \
  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 survivor-deploy
```

## Files

- `survivor.gno` is the realm.
- `survivor_test.gno` has the unit tests.
- `filetests/` has an end to end test that runs the real flow.
