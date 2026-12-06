# commitreveal

Fair, verifiable randomness for Gno realms using a commit-reveal protocol.
Pure package: no chain imports, so it is easy to test and keeps working when
chain APIs change. Your realm passes in addresses and block heights as plain values.

## How a round works

1. **Commit** (height <= commitEnd): each player submits `MakeCommitment(addr, secret)`.
2. **Reveal** (commitEnd < height <= revealEnd): each player reveals their secret; it is checked against the commitment.
3. **Finalize**: all revealed secrets are hashed (in commit order) with the round id into a seed.
4. **Draw**: `IntN`, `PickWinner`, `Shuffle`, `Uint64` derive values from the seed. No modulo bias.

## Usage (inside a realm)

```go
round, _ := commitreveal.NewRound("raffle-1", commitEnd, revealEnd, 2)

round.Commit(callerAddr, commitment, currentHeight)
round.Reveal(callerAddr, secret, currentHeight)
round.Finalize(currentHeight)

winner, _ := round.PickWinner(0)
noShows, _ := round.Forfeited() // slash deposits here
```

Players can compute their commitment off-chain: sha256 of
`"commitreveal/v1/commit|" + len(addr) + ":" + addr + "|" + len(secret) + ":" + secret + "|"`.

## Security notes

- Unpredictable as long as one participant uses a random secret and reveals.
- Last-revealer bias: a player who withholds their reveal can pick between two outcomes. Use `Forfeited()` to penalise no-shows and set `minReveals` sensibly.
- Secrets must be high entropy (use 16+ random bytes), otherwise they can be brute-forced from the commitment.
- Commitments include the player address, so copying another player's hash is useless.

## Run the tests

```
gno mod init gno.land/p/<your-namespace>/commitreveal   # creates the module file for your gno version
gno test -v .
```
