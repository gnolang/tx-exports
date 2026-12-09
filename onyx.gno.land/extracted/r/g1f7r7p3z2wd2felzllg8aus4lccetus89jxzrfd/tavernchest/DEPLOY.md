# Tavern Chest — Testnet Deploy Pack (Onyx, `onyx-1`)

## UPDATE — Wed Dec 9, 18:48 WAT: deployer address known, deploy NOT done

**Deployer address:** `g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd`
**Paths renamed to it:** `gno.land/r/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/tavernchest` and `gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0` (in `gnomod.toml`, `chest.gno`, `render.gno`, `chest_test.gno`, `p/chest/v0/gnomod.toml`).
**Tests re-run under the real paths, Dec 9, Gno v1.8.0: 21/21 pass, 0 fail** (scoring package 9/9, realm 12/12).

**Toolchain installed on this machine, Dec 9:** Go 1.25.4 (`/usr/local/go/bin/go`), gnolang/gno cloned at tag **v1.8.0** (`~/gno`, commit `fc79041`), `gno` and `gnokey` built to `/usr/local/bin` (both report version `develop`, as source builds do).

**STOP — two blockers found while preparing the deploy, so nothing was signed or broadcast:**

1. **Balance is 300 GNOT — corrected Dec 9, 18:57 WAT.** An earlier read dropped a zero and said 30 GNOT. Re-checked live via the Onyx RPC ABCI query (`auth/accounts/<address>`): coins `300000000ugnot` = **300 GNOT**, account number 7391, sequence 0 (no tx sent yet), and Lahd's Adena screenshot shows 300 GNOT on Onyx. Estimated storage deposits: package 8,226 bytes × 100 ugnot = **822,600 ugnot (~0.823 GNOT)**; realm 47,987 bytes × 100 ugnot = **4,798,700 ugnot (~4.80 GNOT)**; total ~5.62 GNOT locked while deployed, plus gas fees, plus the 30 GNOT Cup pool = **~37–38 GNOT needed, well within the 300 GNOT on hand**. No top-up needed.
2. **No signing key here, and gnokey cannot reach the Onyx RPC from this machine.** Only the public address was given — no seed phrase or private key was asked for, imported, or created. `gnokey maketx addpkg -simulate only` fails with `Key key with address g1f7r7… not found`, because simulation needs the signer's key in the local keybase. Separately, `gnokey query` / maketx against `https://rpc.onyx.testnets.gno.land:443` fails from this VM (`tls: first record does not look like a TLS handshake`) — the VM's egress proxy breaks gnokey's TLS handshake, while curl reaches the same RPC fine (status: `onyx-1`, height 1739624 at check time). **The signing step must run on a machine with direct internet, gnokey v1.8.0, and the deployer key imported there** — or via Adena in a live browser session. The exact commands are in `deploy-commands.sh` in this folder (key name left as `<KEYNAME>`; gas values are reference values from other Onyx entrants, NOT simulated — re-simulate on the signing machine first, step A in that file).
3. **Correction to §2 below:** `-simulate` is NOT a boolean flag in gnokey v1.8.0. The dry-run form is `-simulate only` (and it still needs `-gas-wanted`). The commands in §2 have been superseded by `deploy-commands.sh`; use that file, not the old §2 block.

**Target: v1 live on Onyx on Fri Dec 12, 2026**, so the Tavern Chest Cup can open Dec 13 and finish Dec 16, and the submission goes in Dec 17, 20:00 Lagos (deadline Dec 18, 02:00 Lagos / 01:00 UTC).

**Status at writing (Wed Dec 9, 18:39 WAT): build done, nothing deployed, nothing submitted.**
Tests re-verified Dec 9 with `/tmp/gno` (Gno v1.8.0, via the copy-into-`~/workspace/gno-src/examples/` method in the README):
- Scoring package `p/chest/v0/`: **9/9 pass** — `TestValidateRubric`, `TestWeightedTotal`, `TestCommitHash`, `TestNormaliseHandWorked`, `TestNormaliseMissingAndClamp`, `TestEntryScoreEmpty`, `TestRankEntries`, `TestValidatePrizeTable`, `TestTrancheAmounts`.
- Realm: **12/12 pass** — full lock→claim→reclaim, lock rejected on wrong coins, reveal mismatch rejected, no-reveal drops scores, recusal → 1 judge = unranked, tie-breaks, claim failures, cross-realm cannot spend/claim, judge/non-judge guards, terms frozen, solvency/scorecard/Render, second competition independent.
- **Total: 21/21 pass, 0 fail.** No failures found; nothing was fixed in this pass.

> Note on running the tests: `gno test` run directly in `~/workspace/tavern-chest/` does **not** work — it tries to download `gno.land/p/moul/...` imports from `rpc.gno.land` and fails on the network. Use the README's method: rsync the realm and the scoring package into `~/workspace/gno-src/examples/gno.land/r/demo/tavernchest/` and `.../p/demo/chest/v0/` and run `/tmp/gno test` there.

---

## 0. BLOCKER — read this first

**Update Dec 9, 18:48 WAT:** Go 1.25.4 and gnokey v1.8.0 are now installed on this machine (see the UPDATE at the top). The remaining blockers are (1) no signing key here + gnokey cannot reach the Onyx RPC from this machine — balance is NOT a blocker, 300 GNOT on hand vs ~37–38 GNOT needed. The original §0a–§0b install steps below are kept for a fresh machine; §0c–§0d still apply on the signing machine.

**Nothing below can run until this section is done, and it needs Lahd: a deployer address.** No deploy, no key creation, and no wallet import was done in this preparation — that all waits for him.

### 0a. Install Go (1.25+)

```bash
# Check https://go.dev/dl/ for the current 1.25.x patch release first;
# any Go 1.25+ works. Example version below — verify it on the page.
cd /tmp
wget https://go.dev/dl/go1.25.4.linux-amd64.tar.gz
sudo rm -rf /usr/local/go
sudo tar -C /usr/local -xzf go1.25.4.linux-amd64.tar.gz
echo 'export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin' >> ~/.profile
export PATH=$PATH:/usr/local/go/bin:$HOME/go/bin
go version   # must print go1.25 or higher
```

### 0b. Install the Gno toolchain (gno v1.8.0)

```bash
git clone https://github.com/gnolang/gno.git ~/gno
cd ~/gno
git checkout v1.8.0
# If the v1.8.0 tag does not resolve, use the v1.8.0 release from
# https://github.com/gnolang/gno/releases instead.
go build -o /usr/local/bin/gno ./gnovm/cmd/gno
go build -o /usr/local/bin/gnokey ./gno.land/cmd/gnokey
gno version && gnokey version
```

(Paths verified against the source copy at `~/workspace/gno-src`: `gnovm/cmd/gno/` and `gno.land/cmd/gnokey/main.go` both exist there.)

### 0c. Create or import the deployer key

```bash
# New key — gnokey prints a mnemonic. Write it down OFFLINE (paper /
# password manager). Never commit it, never paste it in chat, never
# screenshot it.
gnokey add <your-key-name>

# OR import an existing key from its mnemonic (gnokey prompts for it):
gnokey add <your-key-name> --recover

# List keys and copy the g1... address — this is <your-address> everywhere below:
gnokey list
```

**`<your-address>` is the deployer address.** It sets the realm path (`gno.land/r/<your-address>/tavernchest`) and the package path (`gno.land/p/<your-address>/chest/v0`). The deployer is also the Cup organiser: it must hold at least 30 testnet GNOT for the Cup pool, plus gas. Keep this key funded and backed up — losing it means losing the organiser's reclaim rights.

### 0d. Fund it from the Onyx faucet

1. Open https://faucet.gno.land and select the Onyx testnet.
2. Paste the deployer `g1...` address and claim. The faucet gives **100 testnet GNOT per claim** (per the README).
3. Check the balance (correct form for gnokey v1.8.0 — `query account` is not a command):
   ```bash
   gnokey query auth/accounts/<your-address> --remote https://rpc.onyx.testnets.gno.land:443
   ```
   (Dec 9 check on Lahd's address returned `300000000ugnot` = 300 GNOT, account 7391, sequence 0 — corrected from an earlier misread of 30 GNOT.)
4. If the balance will not cover deploy gas + the storage deposit + the 30 GNOT Cup pool, claim again if the faucet allows, or fund from a second faucet claim to a second address and send it to the deployer. **Do the funding before Dec 12** — faucet friction has already blocked another Gnome Tavern entrant, and a dry faucet on deploy day kills the schedule.

---

## 1. Set the paths to the deployer address

**Done Dec 9:** paths are already set to `g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd` and re-tested 21/21 (see UPDATE at the top). The steps below are kept for reference / a redeploy under a different address.

The realm path's last element must match the package name (`tavernchest`), so do not use a hyphen.

In `gnomod.toml` and in the `pkgPath` constant at the top of `chest.gno`, replace `gno.land/r/demo/tavernchest` with:

```
gno.land/r/<your-address>/tavernchest
```

Do the same for the scoring package: in `p/chest/v0/gnomod.toml` and in the import at the top of `chest.gno`, replace `gno.land/p/demo/chest/v0` with:

```
gno.land/p/<your-address>/chest/v0
```

**Re-run the tests after the rename** (same copy-into-`gno-src/examples/` method, but under the new paths: `examples/gno.land/r/<your-address>/tavernchest/` and `examples/gno.land/p/<your-address>/chest/v0/`). Expect 21/21 again before deploying. Do not deploy code you have not re-tested under its real paths.

---

## 2. Simulate gas first, then deploy (package first, realm second)

**Superseded Dec 9 by `deploy-commands.sh` in this folder — use that file.** It has the corrected `-simulate only` form, the real address, storage-deposit caps from the actual byte counts, and the balance/RPC blockers written in. The old block below is kept for reference only; note `-simulate` alone is not a valid flag in gnokey v1.8.0.

**Rules:** simulate every transaction before sending it. Do not copy a flat gas fee from another project — the gas fee you offer is deducted in full and never refunded. A realm write also locks 100 ugnot per byte as a refundable storage deposit. Use the simulated values; if a transaction fails for gas, re-simulate — do not just raise the fee blindly.

```bash
REMOTE=https://rpc.onyx.testnets.gno.land:443
KEY=<your-key-name>
ADDR=<your-address>

# --- 2a. Scoring package: simulate, then deploy ---
gnokey maketx addpkg \
  -pkgpath "gno.land/p/$ADDR/chest/v0" \
  -pkgdir p/chest/v0 \
  -simulate -chainid onyx-1 \
  -remote $REMOTE \
  $KEY

gnokey maketx addpkg \
  -pkgpath "gno.land/p/$ADDR/chest/v0" \
  -pkgdir p/chest/v0 \
  -gas-fee <simulated> -gas-wanted <simulated> \
  -chainid onyx-1 \
  -remote $REMOTE \
  $KEY

# --- 2b. Realm: simulate, then deploy (same pattern, -pkgdir .) ---
gnokey maketx addpkg \
  -pkgpath "gno.land/r/$ADDR/tavernchest" \
  -pkgdir . \
  -simulate -chainid onyx-1 \
  -remote $REMOTE \
  $KEY

gnokey maketx addpkg \
  -pkgpath "gno.land/r/$ADDR/tavernchest" \
  -pkgdir . \
  -gas-fee <simulated> -gas-wanted <simulated> \
  -chainid onyx-1 \
  -remote $REMOTE \
  $KEY
```

Record both transaction hashes. If a deploy transaction fails, see §6 (rollback / redeploy) before retrying — do not re-send the same transaction twice.

---

## 3. Verify on gnoweb

`https://testnets.gno.land/r/<your-address>/tavernchest`

Check, in order:
1. **Render tab** — the index page loads: open and finished competitions, total GNOT locked and paid. No error text.
2. **Source tab** — the deployed source matches `chest.gno` / `render.gno` as tested (spot-check `pkgPath` and the function list).
3. **Actions tab** — `CreateCompetition`, `Submit`, `CommitScores`, `RevealScores`, `Finalize`, `Claim`, `Reclaim` are all listed.
4. **Read checks** (no gas; use `gnokey query vm/qeval` or the gnoweb query view):
   - `ListCompetitions()` returns empty, `Totals()` is all zeros, `Balance()` is 0.
5. **RealmCheck** — run RealmCheck on the deployed realm and put the score in the README (required by the plan; it can only run after deploy).

If any check fails, stop — do not create the Cup on a broken deployment. See §6.

---

## 4. Create the Tavern Chest Cup (first competition)

**Cup facts (from the plan):** theme "Best README among Gnome Tavern entries". Pool **30 testnet GNOT = 30,000,000 ugnot**, prize table **[15,000,000, 10,000,000, 5,000,000] ugnot** (15 / 10 / 5 GNOT, ranks 1–3). Rubric: **Clarity 40, Setup steps that work 30, Explains the Gno design 30** (weights sum to 100). **3 judges from outside the team** — their `g1...` addresses must be known before this call; the organiser cannot be a judge, and judges cannot submit entries.

**Deadlines are durations in blocks from creation** (code: `SubmitEnd = now + submitBlocks`, then each phase adds its duration). Block time on Onyx is ~5 seconds, so 1 day ≈ 17,280 blocks — approximate, so recompute from the actual creation time and pad, never cut it fine.

Worked example, anchored to **creation on Sat Dec 13, 09:00 Lagos** (08:00 UTC):

| Phase | Ends (Lagos) | Duration from previous phase | Blocks |
|---|---|---|---|
| Submissions | Tue Dec 15, 12:00 | 51 h | 36,720 |
| Commit | Tue Dec 15, 23:59 | 12 h | 8,640 |
| Reveal | Wed Dec 16, 23:59 | 24 h | 17,280 |
| Claim | Thu Dec 17, 12:00 | 12 h | 8,640 |

Create the Cup (organiser = deployer key; the call sends the whole 30 GNOT pool — it must equal the prize table exactly, or the call panics):

```bash
# Simulate first. If your gnokey version does not recognise -simulate
# on `call`, check `gnokey maketx call --help` and drop the flag.
gnokey maketx call \
  -pkgpath "gno.land/r/$ADDR/tavernchest" \
  -func CreateCompetition \
  -send 30000000ugnot \
  -args "Tavern Chest Cup" \
  -args "Clarity" -args "Setup steps that work" -args "Explains the Gno design" \
  -args 40 -args 30 -args 30 \
  -args <judge-1-address> -args <judge-2-address> -args <judge-3-address> \
  -args 15000000 -args 10000000 -args 5000000 \
  -args 36720 -args 8640 -args 17280 -args 8640 \
  -gas-fee <simulated> -gas-wanted <simulated> \
  -chainid onyx-1 \
  -remote $REMOTE \
  $KEY
```

Argument order (must match `CreateCompetition(title, criteriaNames, criteriaWeights, judges, prizeTable, submitBlocks, commitBlocks, revealBlocks, claimBlocks)`): one `-args` per value; slice elements are passed as separate `-args` flags, in order — slice expansion (`...`) is not supported. **Recompute the four block numbers from your real creation time**; the numbers above are only correct for a Dec 13, 09:00 Lagos creation. If you create the Cup later, the submission deadline stays Dec 15, 12:00 Lagos, so the submit duration shrinks.

After creation, verify on gnoweb: `:c/1` shows the rubric, judges, prize table, deadlines and phase; `Solvency(1)` shows locked 30,000,000 ugnot, paid 0, solvent.

### Cup operations after creation

- **Entrants submit** (`Submit`, compID `1`): title, repo link, optional realm path. One per builder, before the submission deadline. Judges cannot submit.
- **Judges commit** (`CommitScores`, compID `1`, entryID, hash): the hash is `sha256(entryID + "|" + scores-comma-joined + "|" + reason + "|" + salt)`, hex-encoded — see `CommitHash` in `p/chest/v0/scoring.gno`. Judges must compute it offline with the exact same format, or the reveal will be rejected. Publish the format to the judges before Dec 15.
- **Judges reveal** (`RevealScores`, compID `1`, entryID, scores as separate `-args` per criterion, reason ≤200 chars, salt): after the commit deadline, before the reveal deadline.
- **Finalise** (`Finalize`, compID `1`): anyone, after the reveal deadline. Then winners **claim** the 25% upfront tranche, and **claim tranches** 1 and 2 after a majority of judges approve each (`ApproveTranche` / `ClaimTranche`). Film the claims for the demo.
- **Reclaim** (organiser, after the claim deadline): returns unclaimed prizes and unused slots.

---

## 5. Cup timeline and what must be ready before Dec 12

| When | What |
|---|---|
| **Before Dec 12** | **Toolchain + key + funding (§0)** — gnokey installed, deployer key created/imported, ≥30 GNOT + gas in it. This is the new blocker; nothing else on this list unblocks the deploy. |
| **Before Dec 12** | **3 outside judges recruited and confirmed**, with their `g1...` addresses in hand. They must not be entrants, and they need an Adena wallet + testnet GNOT for gas (commit/reveal are paid calls). Recruit in #gnome-tavern-hackathon on Discord and on X. Without 3 confirmed judges there is no Cup — an entry needs ≥2 revealing judges to rank. |
| **Before Dec 12** | **Judge briefing written**: commit-hash format (see §4), the commit/reveal windows, the rubric, and the recusal rule. Judges commit on Dec 15 and reveal on Dec 16; they need to know the exact hours, not just the dates. |
| **Before Dec 12** | **Entrant outreach drafted** (post Dec 13, reminder Dec 14): one post in #gnome-tavern-hackathon, one on X. Angle: a free README review from three judges, small prize. Target 10+ outside Gnome Tavern builders. No team wallets as entrants or judges — self-generated usage does not count and could get the entry disqualified. |
| **Before Dec 12** | **Public repo ready** (MIT license, tagged v1.0 release) — the submission needs it, and the Cup entrants will look at it. |
| **Before Dec 12** | **README live-links section left blank to fill in** with the real Onyx gnoweb URLs after deploy (do not publish demo/localhost links as the deployment). |
| Dec 12 | Deploy (§2), verify (§3), create the Cup (§4). |
| Dec 13 | Cup opens; outreach post goes out. |
| Dec 15, 12:00 Lagos | Submissions close. Judges commit the same day. |
| Dec 16 | Judges reveal; finalise; winners claim (film it). |
| Dec 17, 20:00 Lagos | Submit to DoraHacks (demo video ≤3 min, README, Cup numbers). |
| Dec 18, 02:00 Lagos | Hard deadline. |

---

## 6. Rollback / redeploy notes

- **There is no upgrade or rollback on-chain.** A deployed realm/package is immutable. A bad deploy is fixed by deploying a **new** package/realm at a **new path** — and the path is tied to the deployer address, so a redeploy under the same address needs a different last path element (e.g. `tavernchest2`), or a new deployer address. Keep the old deployment's links and note them as superseded in the README; do not delete anything from the submission record.
- **If `addpkg` fails on gas:** re-simulate, do not guess a higher fee. A failed transaction still costs the gas it used. Check the error in the transaction receipt before retrying.
- **If the package deploys but the realm fails:** the package stays deployed and usable. Fix the realm code, re-test (21/21), and deploy only the realm again against the already-deployed package path — but only if the realm code still imports exactly that package path.
- **If the Cup creation panics (wrong pool, bad rubric, duplicate judge, organiser as judge):** no competition is created and no coins move (the call reverts). Fix the arguments and retry — the 30 GNOT stays in the organiser's wallet. **Never** retry a Cup creation that actually succeeded; check `ListCompetitions()` first, or you will lock a second 30 GNOT pool.
- **If a judge misses commit or reveal:** by design, their scores are dropped and the ranking still holds (tested). Do not try to fix it on-chain — there is no function for it. Report it on the judge's scorecard, which is the honest outcome.
- **If the testnet resets or the deployment disappears before judging:** redeploy from the same code with the deploy scripts in §2, re-create the Cup only if the Cup has not run yet, and re-record the demo. Keep the deploy transaction hashes and the gnoweb links in the README so a redeploy is a repeat, not a rebuild.
- **If v1 slips past Dec 12:** per the plan, tranches move to after submission; the Cup does not move. Worst case, drop commit-reveal to a single reveal step — but that is a code change, so it needs a full re-test before deploy.

---

## 7. Submission checklist (all ticked by Dec 17, 20:00 Lagos)

- [ ] Package and realm deployed on Onyx (`onyx-1`), both gnoweb links
- [ ] Public repo with MIT license and tagged v1.0 release
- [ ] README: one-line pitch, live links, judges' two-minute path, three gnokey commands to try, architecture, security rules and tests, RealmCheck score, limits, unofficial-project notice
- [ ] Demo video under 3 minutes: problem in 15 seconds, then the Cup from locked pool to claimed prize, then the audit page
- [ ] Short description on DoraHacks, with the Cup's numbers (entrants, judges, GNOT paid)
- [ ] `gno test` passing on both packages, command in the README
- [ ] No "Gno" prefix anywhere in names or branding
- [ ] Final read-through: every claim in the README matches what's deployed
- [ ] KYC documents ready in case of a win (deadline Dec 22)

**Do not deploy to mainnet (`gnoland-1`) for the hackathon submission.** Mainnet is retention-phase only, after Dec 21.
