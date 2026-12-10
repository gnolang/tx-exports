# Tavern Board — a bounty board with escrow on Gno.land

> Gnome Tavern Hackathon (Gno.land), December 2026. Built for the
> hackathon; the live deployment link is filled in after the Onyx
> testnet deploy (13 Dec).

**What it is.** A notice board for the tavern, on-chain. Anyone can post
a quest (title, description, reward, deadline) and the reward is locked
in escrow in the realm at posting time. Someone else claims the quest,
submits proof (a URL), and the poster approves the proof — only then
does the escrow pay out to the claimer. The poster can cancel an open
quest for a full refund. No frontend is needed: the realm renders
itself as a web page through gnoweb (`Render`).

**Why it matters for Gno.** Builders looking for paid work and projects
looking for help have no on-chain place to meet. Tavern Board is that
place, with the money held by the chain instead of by trust — and it is
genuinely Gno-native: realm state, escrow through the banker, and a
free web UI from `Render`.

## Live deployment

- Testnet (Onyx): _TBD — deploy 13 Dec 2026_
- Realm path: `gno.land/r/<address>/tavernboard` (address TBD at deploy)
- Browse it at `https://latest.testnets.gno.land/r/<address>/tavernboard`
  (Content / Source / Actions tabs).

## How it works

| Step | Call | Rule |
|---|---|---|
| 1. Post | `PostQuest(title, description, reward, deadline)` with `-send <reward>ugnot` | Reward > 0, deadline a future unix timestamp; the `-send` amount must equal `reward` exactly |
| 2. Claim | `ClaimQuest(id)` | Only while Open; one active claim; the claim lasts 3 days |
| 3. Prove | `SubmitProof(id, proofURL)` | Only the claimer, only while Claimed |
| 4. Pay | `ApproveProof(id)` | Only the poster, only while Submitted; pays the full reward to the claimer |
| 4b. Reject | `RejectProof(id)` | Only the poster; returns the quest to Claimed so new proof can be submitted |
| — Cancel | `CancelQuest(id)` | Only the poster, only while Open; full refund |
| — Expire | `ExpireQuest(id)` | Anyone; settles lapsed claims (back to Open) and past-deadline quests (refund to poster) |

Statuses: `Open → Claimed → Submitted → Completed`, plus `Cancelled`
(refund). A `Submitted` quest never expires — the proof arrived in
time, so the poster may still approve after the deadline. Expiry is
lazy: there is no on-chain scheduler, so an expired quest stays visible
until someone calls `ExpireQuest` (or `ClaimQuest` / `CancelQuest` /
`SubmitProof`, which check the claim window first). Block time is only
precise to about a minute, so deadlines are day-scale by design.

**Safety properties** (all enforced in the realm, no trusted party):

- The poster cannot pull escrow out after a claim exists (`CancelQuest`
  only works while Open).
- The claimer cannot take the reward without approval (only
  `ApproveProof`, only by the poster, pays out).
- A second claim on a claimed quest fails; proof from anyone but the
  claimer fails; approval by anyone but the poster fails.
- Every coin movement is checked against the attached `-send`
  (`IsUserCall` + `unsafe.OriginSend`), so intermediate realms and
  scripts cannot fake a payment.

## Try it (testnet)

```sh
# Post a quest with a 1 GNOT reward, deadline 7 days from now
DEADLINE=$(($(date +%s) + 604800))
gnokey maketx call -pkgpath "gno.land/r/<address>/tavernboard" \
  -func "PostQuest" -args "Write the tavern guide" -args "A short guide for new visitors" \
  -args 1000000 -args $DEADLINE -send 1000000ugnot \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 \
  -remote https://rpc.latest.testnets.gno.land:443 <your-key>

# Claim it (another key), submit proof, approve it (poster key)
gnokey maketx call -pkgpath "gno.land/r/<address>/tavernboard" \
  -func "ClaimQuest" -args 0 -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <claimer-key>
gnokey maketx call -pkgpath "gno.land/r/<address>/tavernboard" \
  -func "SubmitProof" -args 0 -args "https://example.com/proof" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 \
  -remote https://rpc.latest.testnets.gno.land:443 <claimer-key>
gnokey maketx call -pkgpath "gno.land/r/<address>/tavernboard" \
  -func "ApproveProof" -args 0 -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <poster-key>
```

Use `-gas-wanted 5000000 -gas-fee 5000ugnot`: the docs' 2,000,000
example runs out of gas on real escrow calls (proven in the Day-1 spike).

## Development

Requires the Gno toolchain v1.8.1 (`gno`, `gnokey`, `gnodev`) and
`GNOROOT` pointing at a v1.8.1 source checkout — the binary-only
install points `GNOROOT` at a build-machine path that does not exist:

```sh
export GNOROOT="$HOME/workspace/gnome-tavern/gno-src"
export PATH="$HOME/.gno/bin:$PATH"

gno fmt ./...
gno lint ./...
gno test ./... -v
gnodev .   # local devnet + gnoweb at http://127.0.0.1:8888
```

Tests cover the full lifecycle, cancel/refund, reject-and-resubmit,
lazy claim expiry, deadline-expiry refund, the list filter, and Render.
Negative guard behaviour (approve by a non-poster, second claim,
submit by a non-claimer, wrong `-send` amount) cannot be unit-tested —
Gno panics abort the test suite in v1.8.1 — so it is proven on the
local devnet instead; see `BUILD-REPORT.md` for the commands, tx
hashes, and balances.

## Layout

```
tavern-board/
  gnomod.toml            # module = "gno.land/r/<address>/tavernboard" (address TBD)
  tavern_board.gno       # realm: state, crossing functions, Render
  tavern_board_test.gno  # unit tests (success paths + state)
  BUILD-REPORT.md        # fmt/lint/test results + devnet proof
  README.md
  LICENSE (MIT)
```

## Known limitations

- Expiry is lazy (no scheduler on-chain); minute precision, not seconds.
  On a local `gnodev` devnet, chain time only advances when a block is
  produced, so an expiry needs a successful transaction after the
  deadline before `ExpireQuest` sees it; on a live chain blocks flow
  continuously, so the lag is at most one block.
- No dedicated frontend — the UI is the gnoweb `Render` page plus
  `gnokey` calls.
- Quest titles should avoid the `|` character (it would break the
  Markdown table in `Render`).
- One realm, one board; no per-user reputation or dispute arbitration
  beyond reject-and-resubmit.
