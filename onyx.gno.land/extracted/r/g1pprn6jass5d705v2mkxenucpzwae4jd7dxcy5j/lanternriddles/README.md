# 🏮 Lantern Riddles

A permissionless riddle game realm for [Gno.land](https://gno.land), built for the
**Gnome Tavern Hackathon** (DoraHacks). Independent community project — not an
official Gno.land product.

Anyone can hang a riddle on the lantern board. The answer itself **never touches
the chain**: the poster submits only the SHA-256 hash of the normalized answer
plus a salt. Anyone else can guess; the first correct guess lights the lantern,
closes the riddle, and awards points to both solver and poster.

- **Live on Onyx testnet:** _deployment pending faucet funds — link added at deploy time_
- **Realm path:** `gno.land/r/g1pprn6jass5d705v2mkxenucpzwae4jd7dxcy5j/lanternriddles`

## How it works

| Function | What it does |
| --- | --- |
| `HashAnswer(answer, salt)` | Pure helper (free qeval query). Returns the commitment to post. Answers are normalized: lowercase, trimmed, inner whitespace collapsed — `"  The   Moon "` matches `"the moon"`. |
| `PostRiddle(question, hint, answerHash, salt)` | Hang a riddle. One open riddle per address keeps the board fresh. Returns the riddle id. |
| `Guess(id, answer)` | Try an answer. Returns `"correct"` or `"wrong"`. The poster cannot guess their own riddle. |
| `CloseRiddle(id, revealAnswer)` | Poster takes their riddle down; a correct reveal is verified against the hash and shown on the board. |
| `SetName(name)` | Display name for the leaderboard. |
| `Render(path)` | The public board: open riddles, recently solved, leaderboard, how to play. |
| `Stats()` / `GetRiddle(id)` / `Leaderboard()` | Read-only summaries for qeval. |

**Scoring:** solving earns 10 points, +5 bonus if solved within the first
3 guesses. The poster earns 3 points when their riddle is solved — good riddles
pay off, unsolvable ones don't.

Events (`RiddlePosted`, `GuessWrong`, `RiddleSolved`, `RiddleClosed`, `NameSet`)
are emitted for indexers and frontends.

## Play from the CLI

```sh
# 1. Compute your commitment (free query, no gas)
gnokey query vm/qeval \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  -data 'gno.land/r/g1pprn6jass5d705v2mkxenucpzwae4jd7dxcy5j/lanternriddles.HashAnswer("the moon", "my-salt")'

# 2. Post the riddle
gnokey maketx call \
  -pkgpath gno.land/r/g1pprn6jass5d705v2mkxenucpzwae4jd7dxcy5j/lanternriddles \
  -func PostRiddle \
  -args "I shine at night but I am not a star. What am I?" \
  -args "look up" \
  -args "<hash from step 1>" \
  -args "my-salt" \
  -gas-fee 1000000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <your-key>

# 3. Guess someone else's riddle
gnokey maketx call \
  -pkgpath gno.land/r/g1pprn6jass5d705v2mkxenucpzwae4jd7dxcy5j/lanternriddles \
  -func Guess -args 1 -args "the moon" \
  -gas-fee 1000000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <your-key>
```

## Run the tests

Requires the Gno toolchain v1.8.x (see https://docs.gno.land/builders/install/)
with `GNOROOT` pointing at a matching source tree:

```sh
export GNOROOT=$HOME/gno-src   # gnolang/gno checkout at v1.8.1
gno test -v .
gno lint .
```

9 tests cover: answer normalization, post → wrong guess → solve flow, quick-solve
bonus, poster-cannot-guess, one-open-riddle rule, close-with-verified-reveal,
leaderboard ordering, Render output (including that it never leaks the answer),
and invalid inputs.

## Design notes

- **Commit–reveal by hash:** the realm stores only `sha256(normalize(answer)+":"+salt)`.
  Guesses are hashed in-realm and compared. This is a casual game, not a vault:
  short answers with a known salt are dictionary-attackable if the hash leaks,
  so pick a salt you don't reuse elsewhere.
- **No coins move.** Points are pure reputation, so there is nothing to drain,
  no banker, and no economic attack surface.
- **Anti-spam is structural:** one open riddle per address, bounded text lengths,
  markdown metacharacters stripped before anything reaches `Render`.
- **Stdlib only** (`chain`, `crypto/sha256`, `encoding/hex`, `strconv`, `strings`)
  — no external package dependencies to break at deploy time.

## License

MIT
