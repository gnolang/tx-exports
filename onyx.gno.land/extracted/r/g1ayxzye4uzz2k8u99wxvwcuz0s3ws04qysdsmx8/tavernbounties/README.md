# Tavern Bounties

A bounty board with **real escrow** on [Gno.land](https://gno.land) — built
for the **Gnome Tavern Hackathon** (DoraHacks, $40,000 in GNOT, deadline
2026-12-18 08:00 WIB).

Anyone can post a small job and lock its reward (ugnot) in the realm.
A hunter claims the job, submits proof, and the poster releases the
reward — the realm pays the hunter automatically from escrow. The poster
can cancel an unclaimed bounty and get a full refund. If the poster goes
silent after proof is submitted, the hunter can claim the reward through
a block-height timeout.

## How it works

| Step | Call | Who | Result |
|------|------|-----|--------|
| 1. Post | `PostBounty(title, description, reward, deadlineBlocks)` + send exactly `reward` ugnot | anyone | bounty `Open`, reward locked in escrow |
| 2. Claim | `ClaimBounty(id)` | any hunter (not the poster) | bounty `Claimed` |
| 3. Proof | `SubmitProof(id, proof)` | the hunter, before the deadline block | bounty `ProofSubmitted` |
| 4. Release | `ReleaseBounty(id)` | the poster | bounty `Done`, hunter paid the full reward |
| 5. Cancel | `CancelBounty(id)` | the poster, only while `Open` | bounty `Cancelled`, poster refunded in full |
| 6. Timeout | `ClaimTimeout(id)` | the hunter, only after the deadline, only with proof | bounty `Done`, hunter paid |

Read-only calls: `GetBounty(id)`, `ListBounties()`, `Stats()`.
The board is rendered by gnoweb from `Render(path)`: `/` board + stats,
`/bounty/<id>` detail, `/help` how-it-works.

## Security notes

- `PostBounty` only accepts **direct user calls** (`cur.Previous().IsUserCall()`),
  so no intermediate realm can consume the payment envelope.
- The reward is verified **twice**: the send envelope must equal the reward
  exactly, and the realm's actual ugnot balance must cover all locked escrow
  after the post. A shortfall panics and the transaction reverts.
- Payouts move coins only from this realm's own balance, only to the
  recorded hunter (release/timeout) or poster (cancel).
- All user-supplied text is escaped before it reaches `Render` output, so
  titles, descriptions, and proofs cannot inject markdown structure.

## Files

| File | What it is |
|------|-----------|
| `tavernbounties.gno` | state machine + escrow (banker) |
| `render.gno` | gnoweb pages (board, detail, help) + vendored markdown escaper |
| `tavernbounties_test.gno` | 14 unit tests (pure logic, stats, Render) |
| `filetests/z_0`–`z_9_filetest.gno` | 10 filetests: full escrow flows, rejections, Render |
| `gnomod.toml` | module (see the placeholder note below) |
| `deploy.sh` | deploy runbook (simulate → addpkg → smoke test) |

## Test locally

Requires the Gno toolchain v1.8.1 and a `GNOROOT` source checkout:

```sh
export PATH="$HOME/.gno/bin:$PATH"
export GNOROOT=~/gno-src        # git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno.git ~/gno-src
cd ~/workspace/dorahacks/gnome-tavern
gno fmt -diff . filetests/      # formatting must be clean
gno lint .                      # must be clean
gno test .                      # 24 tests: 14 unit + 10 filetests, all green
```

The filetests import the realm by its module path, so they need a
workspace marker for local resolution. This repo ships with the
workspace already set up for the local dev machine:

- `~/workspace/dorahacks/gnowork.toml` (empty marker = workspace root)
- `~/workspace/dorahacks/gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties` → symlink to this dir

If you move the repo, recreate those two (marker + symlink) or the
filetests will try to download the realm from the chain RPC.

## Deploy (Onyx testnet)

> ⚠️ A realm **cannot be redeployed at the same path**. Deploy only after
> `gno test` is green. See `deploy.sh` — it simulates first.

```sh
# 1. Deployer key (testnet-only key, never a funded key)
gnokey add tavern-dev

# 2. Fund it from the faucet (hCaptcha, one time):
#    https://faucet.gno.land  → paste the g1 address of tavern-dev

# 3. Update the module path to the real deployer address FIRST:
#    gnomod.toml: module = "gno.land/r/<g1-deployer>/tavernbounties"
#    and the import in filetests/z_*_filetest.gno, then re-run gno test.

# 4. Simulate, then deploy:
./deploy.sh tavern-dev
```

Live deployment (after deploy): `https://latest.testnets.gno.land/r/<g1-deployer>/tavernbounties`
and `https://onyx.testnets.gno.land` (explorer).

## Module path placeholder

`gnomod.toml` currently says `module = "gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties"`.
That path is for **local testing only**. Before deploying, replace `dev`
with the real deployer `g1…` address (and update the same path in the
filetest imports), then re-run `gno test` to confirm everything is still
green. The realm's on-chain path becomes
`gno.land/r/<g1-deployer>/tavernbounties`.

## Hackathon

- Competition: Gnome Tavern Hackathon, DoraHacks — https://dorahacks.io/hackathon/gnome-tavern
- Prize: $40,000 in GNOT (upfront $10,000: 1st $2,000, 2nd $1,000, 14× Builder Award $500; retention up to $30,000, conditional)
- Judging: Technical 40%, User appeal 20%, Creativity 20%, Documentation & demo 20%
- Submission deadline: 2026-12-18 08:00 WIB (2026-12-18 01:00 UTC)
