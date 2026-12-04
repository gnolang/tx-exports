# 🍺 Tavern Trivia

**One question a day. Commit your answer with a hash, claim your points after the reveal.**

Tavern Trivia is a daily quiz realm on [Gno.land](https://gno.land), built for the
Gnome Tavern Hackathon. Every UTC day has one question with four options. The
curator commits to the correct answer with a SHA-256 hash when the question is
created, so the answer can never be changed after players commit. Players
commit to their own answer the same way, so nobody can copy anyone else. The
next day the answer is revealed, and players claim points by opening their
commitment. Correct answers build streaks; seasons split a GNOT pot between
the top three players.

- **Realm:** `gno.land/r/g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr/taverntrivia`
- **Play it:** open the realm on [Onyx testnet gnoweb](https://onyx.testnets.gno.land/r/g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr/taverntrivia) — read the board, use the **Actions** tab to play.

## Why commit-reveal?

A quiz on a public chain has two cheating problems:

1. **Players copying each other.** Every transaction is public, so plain
   answers would let late players copy early ones. Tavern Trivia stores only
   `hex(sha256("index:salt"))` per player. Your answer stays hidden until
   you open it at claim time, and opening a different answer than the one
   you committed is impossible — the realm checks the hash.
2. **The curator moving the goalposts.** The correct answer is committed as
   a hash at question-creation time. `RevealAnswer` only succeeds with the
   exact `(index, salt)` pair matching that hash, so the answer cannot be
   swapped after seeing everyone's commits.

## How it works

| Step | Call | What happens |
|---|---|---|
| 1. Question | `AddQuestion` + `ScheduleQuestion` (curator) | Question enters the bank with a committed answer hash, scheduled for a UTC day |
| 2. Commit | `CommitAnswer(qid, HashAnswer(myIndex, mySalt))` | Your answer is locked for today; one commit per address |
| 3. Reveal | `RevealAnswer(qid, correctIndex, curatorSalt)` | Next day (demo questions: same day, once someone committed); realm verifies against the committed hash |
| 4. Claim | `ClaimPoints(qid, myIndex, mySalt)` | Opens your commitment; correct = 100 pts + streak bonus (10/day, cap 50) + 20 for the first 10 correct claims |
| 5. Seasons | `CreateSeason(name, days)` + GNOT pot | Points inside the window count; `EndSeason` splits the pot 50/30/20; winners `WithdrawPrize` |
| 6. Community | `ProposeQuestion` → `ApproveProposal` | Anyone proposes; the curator approves into the bank |

Playing is free — commits and claims cost only gas. The gnoweb home page
shows today's question, the all-time leaderboard, season standings, and the
question bank. Pages: `:q/<id>`, `:p/<address>`, `:s/<id>`, `:bank`,
`:proposals`, `:how`.

### Computing your commitment

`HashAnswer(index, salt)` is exposed as a view function, and
[`frontend/index.html`](frontend/index.html) computes it in your browser and
builds the `gnokey` command for you. Any SHA-256 tool works:
`hex(sha256("1:my-secret-salt"))`. Keep your salt until claim time — losing
it means you cannot claim that day's points.

### Demo questions

`SeedDemo` schedules three demo questions (today, tomorrow, +2 days). Demo
questions may be revealed the same day once at least one player has
committed, so the whole loop fits in one sitting. Their salts are public on
purpose:

| Question | Correct | Salt |
|---|---|---|
| Which language is Gno based on? | 1 (Go) | `demo-salt-1` |
| How many ugnot make one GNOT? | 2 (1,000,000) | `demo-salt-2` |
| What stops a player from copying? | 1 (commit hash) | `demo-salt-3` |

Production questions must use secret curator salts.

## Develop

Toolchain: Gno v1.8.1 (`gno`, `gnokey`, `gnodev`). The precompiled binaries
bake `GNOROOT` to the CI path, so point it at the matching source tree:

```bash
export PATH="$HOME/.gno/bin:$PATH"
export GNOROOT="$HOME/.gno/src/gno-1.8.1"

gno fmt ./...
gno lint ./...
gno test ./...   # 15 tests: full loop, streaks, season split, all failure paths
gnodev .         # local chain + gnoweb at http://127.0.0.1:8888
```

Local loop (gnodev pre-funds your keys):

```bash
PKG="gno.land/r/g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr/taverntrivia"
R="-chainid dev -remote http://127.0.0.1:26657"
gnokey maketx call -pkgpath "$PKG" -func ClaimCurator -gas-fee 200000ugnot -gas-wanted 20000000 -broadcast $R tavern
gnokey maketx call -pkgpath "$PKG" -func SeedDemo -gas-fee 200000ugnot -gas-wanted 20000000 -broadcast $R tavern
gnokey query vm/qeval -data "$PKG.HashAnswer(1, \"alice-salt\")" -remote http://127.0.0.1:26657
gnokey maketx call -pkgpath "$PKG" -func CommitAnswer -args 1 -args <hash> -gas-fee 200000ugnot -gas-wanted 20000000 -broadcast $R tavern
gnokey maketx call -pkgpath "$PKG" -func RevealAnswer -args 1 -args 1 -args demo-salt-1 -gas-fee 200000ugnot -gas-wanted 20000000 -broadcast $R tavern
gnokey maketx call -pkgpath "$PKG" -func ClaimPoints -args 1 -args 1 -args alice-salt -gas-fee 200000ugnot -gas-wanted 20000000 -broadcast $R tavern
```

## Deploy to Onyx testnet

```bash
# 1. Fund the deployer at https://faucet.gno.land (Onyx testnet)
gnokey query bank/balances/g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr -remote https://rpc.onyx.testnets.gno.land:443

# 2. Deploy
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1wr2vef4r0grmzpxhepnzwutg9eeaacv2rxavxr/taverntrivia" \
  -pkgdir . \
  -gas-fee 1000000ugnot -gas-wanted 20000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  tavern

# 3. Claim curator + seed the demo pack
gnokey maketx call -pkgpath "$PKG" -func ClaimCurator -gas-fee 200000ugnot -gas-wanted 20000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 tavern
gnokey maketx call -pkgpath "$PKG" -func SeedDemo -gas-fee 200000ugnot -gas-wanted 20000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 tavern
```

## Design notes & limits

- **Curator trust.** The curator cannot change answers, but can refuse to
  reveal. Players lose nothing but that day's points (play is free), and
  unrevealed questions stay visible on the board as "awaiting reveal".
- **Salt loss.** A lost player salt forfeits that day's claim. The frontend
  helper derives a default salt from your address + day so casual players
  can re-derive it; competitive players should use a random salt (the
  derivation is public, so a derived salt only protects against casual
  copying, not a determined observer who knows your address — the commit
  still prevents changing your answer, and the correct answer stays hidden
  either way).
- **Sybil.** Points are free; only season pots carry value. Small pots +
  streaks make sybil farming uneconomical at demo scale.
- **Season split.** 50/30/20 with integer math; rounding dust and
  unassigned shares (fewer than 3 scorers) go to rank 1. No scorers → full
  refund to the season creator.

## License

MIT
