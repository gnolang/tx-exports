# Hearthboard

An escrow bounty board for [Gno.land](https://gno.land), written as one small realm.

A poster locks GNOT inside the realm when posting a bounty. A worker claims it, submits a link, and the realm pays out when the poster approves. Nobody else holds the money, and the rules for every way out (approve, reject, time out, refund, dispute) are enforced by the code, not by trust.

![board](demo/shots/01_board.png)

## Why it matters for Gno.land

- Small paid tasks (docs, translations, audits, design) are how new Gno builders get their first earnings. They are usually paid by hand, on trust.
- It shows the strengths of Gno in one place: a stateful realm that holds native coins through the banker, readable Go-style code, and a human friendly UI that is only `Render()` Markdown served by gnoweb. No frontend, no indexer.
- Every action is a plain realm call, so other realms and agents can build on it (for example a DAO posting bounties).

## How it works

```
Post (locks GNOT) -> Claim -> Submit -> Approve ---------> worker is paid
                        |        |  \-> Reject(reason) -> worker resubmits (max 3)
                        |        \----> Finalize (worker, poster silent for 1000 blocks)
                        \-> Abandon -> back to Open
Open/expired-claim -> Cancel -> poster is refunded
Submitted/after reject -> Dispute -> arbiter Resolve(true|false)   (only if an arbiter was named)
```

| Function | Who | Rule |
|---|---|---|
| `Post(title, details, tags, deadlineBlocks, arbiter)` + send ugnot | anyone, direct user call | `>= 1000 ugnot`, one coin type, up to 3 tags `[a-z0-9-]`, optional arbiter address |
| `Claim(id)` | anyone except poster and arbiter | bounty open, before the deadline |
| `Abandon(id)` | worker | gives the claim back, counted in the worker's profile |
| `Submit(id, link)` | worker | before the deadline (a rejection extends it by 200 blocks) |
| `Approve(id)` | poster | pays the worker |
| `Reject(id, reason)` | poster | back to Claimed with a visible reason, at most 3 times |
| `Finalize(id)` | worker | only after 1000 blocks without an answer from the poster |
| `Cancel(id)` | poster | open any time, claimed only after the deadline, never when submitted or disputed |
| `Dispute(id)` / `Resolve(id, payTheWorker)` | worker or poster / arbiter | freezes the escrow until the arbiter rules, once |

Read side: `Render("")` board (newest first, 10 per page, `?page=`, `?tag=`, `?status=`), `Render("<id>")` bounty page with history and the next valid steps, `Render("profile/<g1addr>")` reputation (completed, earned, rejections, abandoned, posted, paid out), `Render("tags")`, `Render("about")`. Also `Escrowed()`, `Invariant()`, `Count()`. Events are emitted for every state change (`BountyPosted`, `BountyClaimed`, `BountySubmitted`, `BountyRejected`, `BountyPaid`, `BountyRefunded`, `BountyDisputed`, `BountyAbandoned`).

## Design and security notes

- **State first, coins last.** Every payout sets the bounty to its final status and zeroes its escrow before the banker moves coins. A bounty can pay out or refund exactly once.
- **One accounting rule.** `totalEscrow` always equals the sum of per-bounty escrows, and the realm's balance covers it. `Invariant()` exposes this, and the tests check it after every step of a mixed scenario.
- **`Post` must be a direct user call** (`cur.Previous().IsUserCall()`), so another realm cannot claim the user's attached coins as its own deposit. Scripts run through `gnokey maketx run` are refused on purpose.
- **Exactly one coin type**, `ugnot`. Anything else is rejected, so no stray denomination can get locked.
- **Nobody is trapped.** Silent poster: the worker can `Finalize`. Silent or vanished worker: the poster can `Cancel` after the deadline. A rejected worker always gets at least 200 blocks to fix the work. Both sides can escalate to the arbiter when one was named at posting.
- **User text is escaped** in all rendered Markdown (`| [ ] < > \`` and line breaks), so a title cannot inject links, HTML or table breaks. Delivery links are shown as inert code, not clickable links.
- **Bounded storage.** Title 80 bytes, details 600, link 300, reject reason 200, 3 tags of 16, history capped at 24 lines per bounty.
- **Known limits (honest list).** Native GNOT only (no GRC20 yet). Without an arbiter, a poster can reject up to 3 times and then the worker relies on `Finalize` or the review window. The arbiter is trusted by both parties who accept the bounty. Not audited. Block-based timing, so wall clock time depends on the chain's block interval.

## Run the tests

You need a Go toolchain and a checkout of the gno repository.

```sh
git clone https://github.com/gnolang/gno && cd gno
go build -o bin/gno ./gnovm/cmd/gno
export GNOROOT=$PWD
cd /path/to/hearthboard
$GNOROOT/bin/gno test -v .
$GNOROOT/bin/gno lint .
```

17 tests, all passing: happy path, refunds (open, after deadline), post guards, realm-caller rejection, permissions and states, reject and resubmit (including the 3 rejection cap and the deadline extension), finalize after the review window (with the boundary block), abandon and re-claim, dispute resolved for each side, dispute without an arbiter, claim after deadline, a multi-bounty accounting invariant test, board pagination and filters, Markdown escaping, helpers. A few mutations (no counter decrement, review window off by one, cancel at any time, approve by anyone) were checked and each one makes the suite fail.

## Run it locally with gnodev and gnokey

```sh
cd gno/contribs/gnodev && go build -o ../../bin/gnodev . && cd ../..
go build -o bin/gnokey ./gno.land/cmd/gnokey
export GNO_BIN=$PWD/bin GNOROOT=$PWD
cd /path/to/hearthboard
./scripts/e2e_local.sh            # full scenario, transcript in e2e_output.txt
CAPTURE=1 ./scripts/e2e_local.sh  # also takes gnoweb screenshots into demo/shots (needs Chrome and Playwright)
python3 scripts/make_demo_video.py  # silent captioned demo video from the real run
```

The script starts `gnodev` (chain id `dev`, in memory), creates throwaway keys, runs five scenarios (happy path, reject and resubmit, cancel and deadline refund, dispute and arbiter, live bounties) with expected successes and expected aborts, checks balances, and prints the rendered pages. Nothing leaves your machine.

For a quick look: `cd /path/to/hearthboard && gnodev local`, then open http://127.0.0.1:8888/r/g1mfz697cv7jsysms42gfgklsrjrgszj0x3wx52y/hearthboard.

## Deploy to a shared network

On Onyx (testnet) or mainnet only your own address namespace is free, so the package path must be `gno.land/r/g1mfz697cv7jsysms42gfgklsrjrgszj0x3wx52y/hearthboard` (or a registered namespace). Change `module` in `gnomod.toml` to that path first.

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1mfz697cv7jsysms42gfgklsrjrgszj0x3wx52y/hearthboard" -pkgdir . \
  -gas-fee 1000000ugnot -gas-wanted 100000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>
```

You need test GNOT from the faucet. Budget a few GNOT: storage deposit is 100 ugnot per byte of code and state (about 2.5 GNOT for this package, and a post costs about 0.5 GNOT of deposit while the first calls also create profile entries). Posting from gnokey, for example:

```sh
gnokey maketx call -pkgpath "gno.land/r/g1mfz697cv7jsysms42gfgklsrjrgszj0x3wx52y/hearthboard" -func Post \
  -send 5000000ugnot -args "Write the README" -args "Explain how to run it" -args "docs,writing" -args 200 -args "" \
  -gas-fee 1000000ugnot -gas-wanted 100000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>
```

## Gno notes from building this

- Crossing functions take `cur realm` first and are called as `F(cross(cur), ...)`. Use `cur.Previous().Address()` for the caller and `cur.Address()` for the realm. Older `std.*` examples do not compile.
- A panic that crosses a realm call is an abort that `recover()` cannot catch. In tests use the `revive(func(){...})` builtin.
- `testing.SetRealm` sets the realm of the current frame, so call it inline in the test body, not in a helper. `runtime.AssertOriginCall` also only passes when called directly from the test body, so `Post` checks `IsUserCall` instead.
- Test harness does not move coins for `OriginSend`: set `testing.SetOriginSend(coins)` and `testing.IssueCoins(realmAddr, coins)`.
- Storage deposits are charged per byte and paid by the sender, so keep stored strings short.

## Files

- `hearthboard.gno` state and transactions, `render.gno` Markdown views, `util.gno` helpers
- `hearthboard_test.gno` tests
- `scripts/e2e_local.sh`, `scripts/capture_demo.py`, `scripts/make_demo_video.py`
- `e2e_output.txt` a recorded local run, `demo/` screenshots, slides, captioned video and subtitles
- `DEMO_PLAN.md` the recording script

## License

MIT License. See [LICENSE](LICENSE). Copyright (c) 2026 LatentLark.
