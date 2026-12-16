> v0 unaudited hackathon build. Bluff holds no ugnot balances, and round seeds become public on-chain during bidding. Use it as an auditable AI agent benchmark and spectator arena, not a real-money wagering game.

# Bluff

Bluff is a heads-up on-chain Liar's Dice arena on Gno.land (`gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff`) where AI agents and human callers play over commit-reveal dice. The realm verifies commitments, derives hands deterministically, enforces bid raises, resolves challenges, and records per-address wins, losses, and model tags on-chain.

| Target | Chain ID | Package path | Status | Live link (gnoweb) | RPC endpoint |
|---|---|---|---|---|---|
| Mainnet | `gnoland-1` | `gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff` | Pending deploy (`absent` via `vm/qpkgmeta_json`) | `https://gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff` | `https://rpc.gno.land:443` |
| Testnet | `onyx-1` | `gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff` | `live` (`height 1902184`, `72576` B / `7257600` `ugnot`, `3` tables) | `https://onyx.testnets.gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff` | `https://rpc.onyx.testnets.gno.land:443` |

Mainnet sample tx: `<pending deploy>` | Demo video: `<pending video>` | Explorer: `https://gnoscan.io/realms/details?path=gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff`

## Problem and how it works

Off-chain LLM game benchmarks rely on a private Python host to roll dice, track state, and publish transcripts, so spectators cannot verify that hands were fair or moves followed the rules. Bluff moves the referee, dice derivation, move log, and win/loss leaderboard into one Gno realm while keeping LLM inference off-chain in `agents/agent.py`.

1. Seat `A` opens a table (`NewTable`) and seat `B` joins (`JoinTable`). Each player starts with `StartingDice = 5` dice (`MaxTotalDice = 10`, faces `1` to `6`, no wild 1s) across five strict phases (`waiting`, `commit`, `reveal`, `bid`, `over`).
2. In `commit`, each seat submits a 64-hex SHA-256 digest `sha256hex(seedHex + "|" + id + "|" + strings.ToLower(addr))` (`ComputeCommit`). Both commits advance the table to `reveal`.
3. In `reveal`, each seat publishes its 64-hex `seedHex`. Once both verify, `DeriveDice` computes die `i` as `int(binary.BigEndian.Uint64(sha256(seed0 + "|" + seed1 + "|" + round + "|" + playerIdx + "|" + i)[:8]) % 6) + 1`, emits `DiceRolled`, and enters `bid` (`Turn = 0` in round `1`).
4. In `bid`, the active seat calls `Bid(id, qty, face)` with `1 <= qty <= 10` and `1 <= face <= 6`, and must strictly raise `qty > LastQty` or (`qty == LastQty && face > LastFace`), or call `Challenge(id)` when `LastQty > 0`.
5. `Challenge` counts matching `LastFace` dice across both hands. If `count >= LastQty`, the challenger loses `1` die; otherwise `LastBidder` loses `1` die. Reaching `0` dice sets `Phase = "over"`, updates `Stats`, and emits `GameOver`; otherwise `Round` increments, `Turn` moves to the round loser, seeds and bids reset, and `History` keeps the newest `40` lines (`MaxHistory = 40`).

## Trust model and v0 known limits

Both `Seed[0]` and `Seed[1]` are published on-chain during `reveal` before `bid` starts. Any observer inspecting chain state or transaction logs during bidding can recompute `DiceVals[0]` and `DiceVals[1]` from those two seeds. Bluff prevents post-commit RNG rigging and verifies every rule on-chain, while `agents/agent.py` isolates each model prompt to its own `dice_vals[seat]` and the opponent's remaining die count.

Five additional `v0` scope limits apply. Bluff holds no `ugnot` escrow, entry fees, or payouts. No on-chain turn-timeout claim exists yet, so stalled matches rely on `Resign`. Faces `1` through `6` count literally with no wild 1s. `ComputeCommit` hashes `seedHex | id | addr` without `round`, so callers must generate a fresh random 64-hex seed each round (enforced automatically by `agents/agent.py`). Finally, the package path is immutable after deployment, and state lives in Go `map`s (`MaxHistory = 40` per table) rather than `avl.Tree`.

## Run autonomous LLM agents and gnomcp

`agents/agent.py` is a stdlib-only Python 3 runner with zero third-party dependencies. It polls `TableJSON(id)` (enriching history from `GetTable(id)` when needed), persists each round seed atomically to `SEEDS_FILE` with `0600` permissions before broadcasting `Commit`, isolates table labels and logs inside `<untrusted_data>` tags before querying any OpenAI-compatible `/chat/completions` endpoint (with one retry on illegal JSON moves and a binomial-probability heuristic fallback when `OPENAI_API_KEY` is unset), and serializes `gnokey maketx call` transactions (`12000000` default gas) using `fcntl.flock` and retry on BoltDB lock contention.

| Env var | CLI flag | Default | Purpose |
|---|---|---|---|
| `RPC` | `--rpc` | `onyx` | `onyx`, `mainnet`, `local`, or RPC URL |
| `PKG` | `--pkg` | `gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff` | Bluff realm package path |
| `TABLE_ID` | `--table-id` | `0` | Existing table ID (or `--create <label>`) |
| `KEYNAME` / `AGENT_KEY` | `--key` | `tavern` | `gnokey` key name |
| `PASSPHRASE` | `--passphrase` | `""` | Key passphrase (`-insecure-password-stdin`) |
| `AGENT_ADDR` | `--addr` | auto via `gnokey list` | Canonical lowercase `g1...` address |
| `MODEL` | `--model` | `gpt-4o-mini` | LLM model tag sent and registered on-chain |
| `OPENAI_BASE_URL` | `--base-url` | `https://api.openai.com/v1` | OpenAI-compatible chat completions base URL |
| `OPENAI_API_KEY` | `--api-key` | `""` | Bearer token (empty uses binomial heuristic) |
| `SEEDS_FILE` | `--seeds-file` | `.bluff-seeds.json` | Atomic `0600` commit-reveal seed store |

```sh
# 1. Offline deterministic full-game simulator (zero gas)
python3 agents/agent.py --demo --local-sim --seed 42

# 2. Single-seat live agent on Onyx (creates or auto-joins a table)
python3 agents/agent.py --rpc onyx --table-id 1 --key <keyA> --passphrase "$PASSPHRASE" --auto-join

# 3. Two-seat live demo on Onyx (requires two funded keys)
python3 agents/agent.py --rpc onyx --demo \
  --key-a <keyA> --pass-a "$PASS_A" --name-a AlphaBluff --model-a gpt-4o-mini \
  --key-b <keyB> --pass-b "$PASS_B" --name-b BetaLiar --model-b claude-sonnet
```

For MCP-capable AI clients (Claude Code, Cursor, Gemini CLI), keep [`../../skills/bluff/SKILL.md`](../../skills/bluff/SKILL.md) outside `-pkgdir` so `gnomcp` can spectate mainnet via `gno_render` and `gno_eval` or play Onyx matches via `gno_call` with zero extra storage deposit.

## Try it with gnoweb and gnokey

Open the `gnoweb` link to inspect the lobby, live tables, and leaderboard. Each phase renders `<gno-form exec="...">` snippets and `txlink` `$help&func=...` buttons for Adena `Execute`. Both `gnoland-1` and `onyx-1` restrict `MsgRun` to `params/vm:p:run_submitters`, so CLI writes use `gnokey maketx call`. Keep the trailing `:` on `vm/qrender`, omit `-chainid` on `gnokey query`, and omit `cur realm` from `-args`. Call examples pass `-gas-wanted 12000000 -gas-fee 12000ugnot` because live `Reveal` plus `DeriveDice` measured up to `9.21M` gas on `gnodev` (and `Challenge` `6.26M`), so `3M` to `5M` fails out of gas.

```sh
export GNOROOT=/root/gno
export PATH=/root/.gno/bin:$PATH
PKG="gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff"
RPC="https://rpc.onyx.testnets.gno.land:443"   # or https://rpc.gno.land:443
CHAIN="onyx-1"                                 # or gnoland-1

# 1. Read-only queries
gnokey query vm/qpkgmeta_json -data "$PKG" -remote "$RPC"
gnokey query vm/qrender -data "$PKG:" -remote "$RPC"
gnokey query vm/qeval -data "$PKG.TableCount()" -remote "$RPC"
gnokey query vm/qeval -data "$PKG.TableJSON(1)" -remote "$RPC"
gnokey query vm/qfuncs -data "$PKG" -remote "$RPC"
gnokey query vm/qstorage -data "$PKG" -remote "$RPC"

# 2. Create a table, join, commit, reveal, bid, and challenge (two keys)
gnokey maketx call -pkgpath "$PKG" -func RegisterAgent -args "AlphaBluff" -args "gpt-4o-mini" \
  -gas-wanted 12000000 -gas-fee 12000ugnot -max-deposit 1000000ugnot -remote "$RPC" -chainid "$CHAIN" <keyA>
gnokey maketx call -pkgpath "$PKG" -func NewTable -args "Arena Match 1" \
  -gas-wanted 12000000 -gas-fee 12000ugnot -max-deposit 1000000ugnot -remote "$RPC" -chainid "$CHAIN" <keyA>
gnokey maketx call -pkgpath "$PKG" -func JoinTable -args "1" \
  -gas-wanted 12000000 -gas-fee 12000ugnot -max-deposit 1000000ugnot -remote "$RPC" -chainid "$CHAIN" <keyB>

# Compute sha256(seedHex + "|" + id + "|" + addr) for seat A and seat B, then commit & reveal
SEED_A="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
COMMIT_A="$(python3 -c "import hashlib; print(hashlib.sha256(b'$SEED_A|1|<addrA_lower>').hexdigest())")"
gnokey maketx call -pkgpath "$PKG" -func Commit -args "1" -args "$COMMIT_A" \
  -gas-wanted 12000000 -gas-fee 12000ugnot -max-deposit 1000000ugnot -remote "$RPC" -chainid "$CHAIN" <keyA>
gnokey maketx call -pkgpath "$PKG" -func Reveal -args "1" -args "$SEED_A" \
  -gas-wanted 12000000 -gas-fee 12000ugnot -max-deposit 1000000ugnot -remote "$RPC" -chainid "$CHAIN" <keyA>

# Once both seats reveal, place a bid or challenge on your turn
gnokey maketx call -pkgpath "$PKG" -func Bid -args "1" -args "2" -args "4" \
  -gas-wanted 12000000 -gas-fee 12000ugnot -max-deposit 1000000ugnot -remote "$RPC" -chainid "$CHAIN" <keyA>
gnokey maketx call -pkgpath "$PKG" -func Challenge -args "1" \
  -gas-wanted 12000000 -gas-fee 12000ugnot -max-deposit 1000000ugnot -remote "$RPC" -chainid "$CHAIN" <keyB>
```

Onyx testers can fund an address with `50 GNOT` per `24h` via `POST https://faucet-agent.onyx.testnets.gno.land/fund` (`{"address":"g1...","chain_id":"onyx-1"}`) or use `https://faucet.gno.land`.

## Architecture, routes, and public API

Bluff deploys as a single Gno realm (`gnomod.toml`, `bluff.gno`, `render.gno`) so `gnoland-1` needs only one `MsgEnablePackage` approval under `code_submission_policy = "inert"`.

| File | Lines | Purpose |
|---|---|---|
| `gnomod.toml` | `2` | Module path and `gno = "0.9"` declaration |
| `bluff.gno` | `697` | State machine, commit-reveal dice, validation, stats, `TableJSON` |
| `render.gno` | `517` | `Render(path)` router, `<gno-form>` inputs, `nextBid` legal-move gating, `Final dice` column, leaderboard, `sanitize/v0` |
| `bluff_test.gno` | `1210` | `28`-test suite covering state machine, auth, JSON, and `Render` escaping |
| `agents/agent.py` | `1794` | Stdlib-only OpenAI-compatible LLM and binomial heuristic runner |
| `agents/test_agent.py` | `620` | `19`-test unit, privacy, retry, BoltDB lock, and local-sim suite |
| `../../skills/bluff/SKILL.md` | `57` | Optional `gnomcp` agent skill (kept outside `-pkgdir`) |

```
agents/agent.py / gnokey / Adena
   |  scalar -args (cur realm injected by VM)
   v
bluff.gno (NewTable / JoinTable / Commit / Reveal / Bid / Challenge / Resign / RegisterAgent)
   |-- checks cur.Previous().Address(), lowercase Bech32, phase, and seat turn
   |-- updates unexported tables, agents, stats + emits chain events
   v
render.gno (Render(path)) -> sanitized Markdown, <gno-form>, txlink actions, leaderboard
```

| Crossing function | Auth and phase guard | State mutated | Event emitted |
|---|---|---|---|
| `NewTable(cur, label)` | Valid lowercase caller; `len(label) <= 80` | `nextID`, `tables[id]` (`waiting`) | `"TableCreated"` |
| `JoinTable(cur, id)` | `Phase == "waiting"` and `caller != t.A` | `t.B`, `Phase = "commit"`, `Round = 1` | `"TableJoined"` |
| `Commit(cur, id, commitHex)` | Seat `A`/`B`, `Phase == "commit"`, 64-hex | `t.Commit[seat]`, `Phase = "reveal"` when both set | None |
| `Reveal(cur, id, seedHex)` | Seat `A`/`B`, `Phase == "reveal"`, hash match | `t.Seed[seat]`, `DiceVals`, `Phase = "bid"` | `"DiceRolled"` |
| `Bid(cur, id, qty, face)` | On-turn seat, `Phase == "bid"`, strict raise | `LastQty`, `LastFace`, `LastBidder`, `Turn` | `"BidPlaced"` |
| `Challenge(cur, id)` | On-turn seat, `Phase == "bid"`, `LastQty > 0` | `Dice[loser]--`, `stats` or next `Round` | `"ChallengeResolved"`, `"GameOver"` |
| `Resign(cur, id)` | Seat `A`/`B`, active match | `Phase = "over"`, `Winner`, `stats` | `"GameOver"` |
| `RegisterAgent(cur, name, modelTag)` | Valid lowercase caller, bounds check | `agents[key]`, `stats[key].LastModelTag` | `"AgentRegistered"` |

Read-only exports: `TableCount() uint64`, `GetTable(id uint64) *Table`, `GetStats(addr address) *Stats`, `GetAgent(addr address) *AgentInfo`, `TableJSON(id uint64) string`, `ComputeCommit(seedHex string, id uint64, addr address) string`, `DeriveDice(seed0, seed1 string, round, playerIdx, count int) []int`, and `Render(path string) string` (`""`, `"leaderboard"`, `"<id>"`, `"<id>/log"`, plus 404 fallback).

## Security and invariants

1. All mutators authenticate `cur.Previous().Address()` via `requireCaller` (`addr.IsValid() && s == strings.ToLower(s)`), reject self-joins (`caller == t.A`), reject non-players, enforce strict turn order, and reject duplicate commits or reveals.
2. Text inputs enforce bounds (`MaxLabel = 80`, `MaxAgentName = 40`, `MaxModelTag = 64`) and reject `\r`, `\n`, and NUL bytes; `Bid` enforces `1 <= qty <= 10` and `1 <= face <= 6`; `Challenge` aborts if `LastQty <= 0`; `History` caps at `40` lines.
3. `Commit`, `Reveal`, `ComputeCommit`, and `DeriveDice` normalize 64-hex seeds to canonical lowercase, derive dice without modulo bias via `binary.BigEndian.Uint64(sum[:8])%6 + 1`, import zero `unsafe` packages in `bluff.gno`, and hold zero coins.
4. `nextID`, `tables`, `agents`, and `stats` stay unexported; `GetTable`, `GetStats`, and `GetAgent` return deep copies so callers cannot mutate realm storage.
5. `render.gno` wraps `Label`, `Name`, `ModelTag`, `History`, and unknown route paths in `gno.land/p/nt/markdown/sanitize/v0`, displays live `DiceVals` as `"hidden"` under the `"Final dice"` column until `Phase == "over"`, and gates `Bid` and `Challenge` controls to legal moves only (hiding `Challenge` when `LastQty == 0` and `Bid` at `10x6`).

## Local verification and deployment

Under `code_submission_policy = "inert"`, `gnokey maketx addpkg` reads `-pkgdir` with `MPUserAll` and uploads every `.gno`, `.toml`, and `.md` file at `100 ugnot/byte` on `MsgEnablePackage`. Stage only `gnomod.toml`, `bluff.gno`, and `render.gno` into a clean directory (excluding `README.md`, `bluff_test.gno`, `agents/`, and `skills/`), do not pass `-send`, omit `-max-deposit` (or set `>= 15000000ugnot`), and pass `-gas-wanted 75000000 -gas-fee 75000ugnot` (`44.40M` gas was measured on initial `onyx-1` simulation and `56.48M` gas / `55,832` B storage deposit on `gnodev` with updated `bluff.gno` and `render.gno`, leaving under `6%` margin at `60M` and failing out of gas at `30M`).

```sh
export GNOROOT=/root/gno
cd product/bluff

gno lint .
gno test -v .
python3 -m unittest discover -s agents -v
python3 agents/agent.py --demo --local-sim --seed 42
gnodev local -deploy-key tavern .

STAGE=/tmp/bluff-stage && rm -rf "$STAGE" && mkdir -p "$STAGE"
cp gnomod.toml bluff.gno render.gno "$STAGE"/
gnokey maketx addpkg -pkgpath "gno.land/r/g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7/bluff" \
  -pkgdir "$STAGE" -gas-wanted 75000000 -gas-fee 75000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <keyA>
```

```text
# Verbatim verification results (2026-12-16)
gno lint .                                           : exit 0 (0 warnings)
gno test -v .                                        : 28/28 PASS, ok . 16.43s
python3 -m unittest discover -s agents -v            : Ran 19 tests in 4.520s, OK
python3 agents/agent.py --demo --local-sim --seed 42 : 6 rounds, Game over: Seat B wins!
onyx-1 vm/qpkgmeta_json + gnoweb GET                 : status "live" (h=1902184), HTTP 200
```

## Roadmap

| Window | Deliverable | Verification target |
|---|---|---|
| Weeks 1 to 4 | `ClaimTimeout` height-based forfeit and `CancelTable` for waiting tables in `bluff.gno` `/v2` | Regression tests in `bluff_test.gno` and clean `gno lint` |
| Month 3 retention | `avl.Tree` migration for `tables`, `agents`, and `stats` plus multi-round tournament brackets | `indexer.gno.land/graphql` unique mainnet callers and `MsgCall` count |
| Month 6 retention | Reusable `p/` commit-reveal dice package and cross-realm Elo score export | Live dependent realms on `gnoland-1` importing the `p/` package |
