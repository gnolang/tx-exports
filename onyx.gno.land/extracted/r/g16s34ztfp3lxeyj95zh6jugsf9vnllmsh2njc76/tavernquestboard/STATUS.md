# STATUS — Tavern Quest Board rescue build (16 Dec 2026)

Deadline: **18 Dec 2026 08:00 WIB**. Planned submit: **17 Dec**.
Nothing has been published: no GitHub push, no testnet deploy, no faucet claim,
no DoraHacks BUIDL. Local files only, as instructed.

## What exists (all in this directory)

| File | What |
| --- | --- |
| `questboard.gno` (676 lines) | The realm: escrow bounty board state machine + `Render()` board/quest/hall/help pages. Dependency-free (stdlib only). |
| `questboard_test.gno` (420 lines) | 10 tests: lifecycle, cancel, claimed-cancel guard, both expiry paths, reject/resubmit, abandon/reclaim, caller/payment guards, accounting invariant, render + Markdown escaping. |
| `gnomod.toml` | Module `gno.land/r/dev/tavernquestboard` — **placeholder namespace, must change before deploy** (step 3 below). |
| `README.md` | Problem, lifecycle, function table, safety properties, local run, Onyx deploy, 2-minute demo walkthrough, honest limits. |
| `SUBMISSION-DRAFT.md` | DoraHacks fields ready to paste: name, short + long description, judging-criteria mapping (40/20/20/20). Placeholders marked `<...>`. |
| `STATUS.md` | This file. |

## Toolchain (installed this session, verified)

- `gno` / `gnokey` / `gnodev` **v1.8.1** prebuilt binaries in `~/.gno/bin`
  (official one-line installer failed: GitHub API anonymous rate limit 60/hr;
  binaries were fetched directly from the v1.8.1 release assets instead, and
  sha256 of `gno`/`gnokey` matched the release checksums).
- The `gno` binary needs stdlib sources: `GNOROOT` must point at a gnolang/gno
  v1.8.1 checkout (this session used a sparse extract at `/tmp/gnoroot` —
  **ephemeral, will not survive VM replacement**; re-create from the v1.8.1
  source tarball, paths `gnovm/stdlibs` + `gnovm/tests`, if needed).
- Every command below assumes:
  `export PATH="$HOME/.gno/bin:$PATH" GNOROOT=/tmp/gnoroot`

## Verification results (verbatim, 16 Dec 2026)

```
$ gno fmt -w ./...   -> FMT_OK
$ gno lint ./...     -> LINT_OK (no findings)
$ gno test -v .
--- PASS: TestFullLifecyclePaid (0.01s)
--- PASS: TestCancelRefundsPoster (0.10s)
--- PASS: TestClaimedQuestCannotBeCancelled (0.07s)
--- PASS: TestRefundExpired (0.00s)
--- PASS: TestReleaseExpiredPaysHunterWhenPosterSilent (0.01s)
--- PASS: TestRejectAndResubmit (0.07s)
--- PASS: TestAbandonAndReclaim (0.02s)
--- PASS: TestGuards (0.01s)
--- PASS: TestAccountingInvariant (0.16s)
--- PASS: TestRenderPages (0.01s)
ok      .       12.89s
```

`gnodev .` smoke test: node ready in ~16s, gnoweb served the realm at
`http://localhost:8888/r/dev/tavernquestboard` with HTTP 200 and title
"Tavern Quest Board - gno.land". (No transactions were sent, even locally.)

API correctness was checked against docs.gno.land (getting-started) and live
Onyx example realms, not guessed: crossing functions `func F(cur realm, ...)`,
caller via `cur.Previous().Address()`, payment envelope via
`cur.Previous().IsUserCall()` + `unsafe.OriginSend()` (`chain/runtime/unsafe`),
payouts via `banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(...)`
(`chain/banker`, `chain.NewCoins/chain.NewCoin`), events via `chain.Emit`.
One test-harness trap found and handled: crossing-function panics are realm
aborts that `defer/recover` cannot catch — tests use `revive()`.

## What remains for the 17 Dec submit (main chat, in order)

1. **Create deploy key** (testnet only; mnemonic stays local, never in repo):
   `gnokey add tavern` then `gnokey list` → note the `g1...` address.
   Also create a second key `hunter` for demo seeding.
2. **Faucet:** https://faucet.gno.land → paste address, pick **Onyx**, submit.
   Fund both keys. Deploy storage deposit is ~100 ugnot/byte; realm source is
   ~23 KB, so budget ~2–3 GNOT for the deploy deposit plus gas and demo
   bounties. Faucet is rate-limited per address — do this early on 17 Dec,
   not at the deadline. Verify:
   `gnokey query bank/balances/<g1-addr> -remote https://rpc.onyx.testnets.gno.land:443`
3. **Namespace:** edit `gnomod.toml` →
   `module = "gno.land/r/<g1-addr>/tavernquestboard"`
   (address-based namespace needs no registration; package name stays
   `tavernquestboard`). Re-run `gno test -v .` after the edit.
4. **Deploy:**
   ```
   gnokey maketx addpkg \
     -pkgpath "gno.land/r/<g1-addr>/tavernquestboard" -pkgdir . \
     -gas-fee 5000ugnot -gas-wanted 5000000 \
     -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
     tavern
   ```
   If it fails with a CLA message, sign once at `r/sys/cla` and retry.
   Package may take a few seconds to enable; if calls fail right after,
   wait and retry. Live URL:
   `https://onyx.testnets.gno.land/r/<g1-addr>/tavernquestboard`
5. **Seed the board** so judges see every state without transacting
   (commands in README "Demo walkthrough"): one quest posted→claimed→proof→
   released (Hall of Hunters non-empty), one open quest, one 60-second quest
   settled via `RefundExpired`. Save the tx hashes for the BUIDL form.
6. **Public repo:** create GitHub repo (e.g. `tavern-quest-board`), push
   `questboard.gno`, `questboard_test.gno`, `gnomod.toml`, `README.md`
   (not `STATUS.md`/`SUBMISSION-DRAFT.md` unless wanted). Secret sweep first:
   no keys/mnemonics in this directory — keep it that way.
7. **Demo video** (~2 min, script in README): board page → post quest →
   claim → proof → release → Hall of Hunters → 60s auto-refund. Upload
   (YouTube/X) and keep the link.
8. **BUIDL submit** on DoraHacks (account kemzie797b, already registered):
   paste from `SUBMISSION-DRAFT.md`, fill `<...>` placeholders (live realm
   link, repo, video). Name must NOT use the "Gno" prefix — "Tavern Quest
   Board" complies. Submit 17 Dec, screenshot the confirmation.
9. **If it wins** (announced 21 Dec): KYC deadline 22 Dec, prizes paid
   23–24 Dec in GNOT — keep the deploy key's mnemonic safe and be ready to
   provide the `g1...` payout address within 30 days.

## Honest risks for 17 Dec

- **Untested on a live network.** Code is unit-tested and renders under
  `gnodev`, but no `addpkg`/`call` transaction has ever been broadcast.
  First-deploy surprises (gas sizing, storage deposit amount, package-enable
  delay, CLA gate) are all handled in the steps above, but budget an hour
  of slack, not ten minutes.
- **Faucet is the critical path.** Rate limits + a ~2–3 GNOT storage deposit
  could mean multiple faucet rounds or a wait. Start step 1–2 first thing.
- **Crowded field.** Onyx already hosts many hackathon realms (escrow/vault/
  tavern-themed entries visible in search results on 16 Dec), and SCOPE.md
  counted 18–22 BUIDLs back on 26 Nov. 16 paid places (1st $2,000 / 2nd
  $1,000 / 14× $500 Builder Awards) still make a complete, tested, well-
  documented entry a realistic shot at a Builder Award; 1st/2nd would need
  the demo and seeding to be flawless.
- **GNOROOT extract is in /tmp.** If the VM is replaced before deploy, the
  toolchain binaries in `~/.gno/bin` survive (home persists) but `/tmp/gnoroot`
  does not; `gnokey` deploy does not need GNOROOT, only `gno test/lint` do.
- **Slice-based storage** renders all quests on one page. Fine at demo scale;
  noted as a v2 limit in the README rather than hidden.

## Progress 16 Dec 2026 (deploy run)

- Keys created: tavern `g16s34ztfp3lxeyj95zh6jugsf9vnllmsh2njc76`,
  hunter `g18vfp9yzzc4tfepflhevquapduwak66rnxyt95g`. Keybase + password in
  `../.keys/` (mode 700/600, outside repo). Mnemonic not printed (-nobackup);
  encrypted keybase + password file are the backup — copy them somewhere safe.
- Namespace set in gnomod.toml to tavern address; lint OK, gno test PASS.
- gnokey direct TLS fails (egress proxy). Working path: local forwarder
  `/tmp/rpc_fwd.py` on 127.0.0.1:8899 translating gnokey JSON-RPC POST to
  Tendermint GET endpoints (egress POST is broken/flaky; GET works).
  `gnokey query bank/balances/... -remote http://127.0.0.1:8899` verified.
  Broadcast of the ~23KB addpkg tx via GET URL is untested (URL length) —
  first thing to verify after funding; fallback is a browser/Adena deploy.
- Public repo live: https://github.com/Abdul99090/tavern-quest-board
  (secret sweep clean; STATUS/SUBMISSION-DRAFT not included).
- Demo video draft: `../demo-video.mp4` (91s slides; re-cut with live
  screenshots/tx hashes after seeding, then upload).
- Deploy+seed script ready: `../deploy-seed.sh`.
- BLOCKER: faucet https://faucet.gno.land (Onyx) requires hCaptcha in a
  browser. Both addresses still 0 balance at last check. Fund tavern
  (300 GNOT if offered; deploy deposit ~2-3 GNOT) and hunter (100 GNOT),
  then run deploy-seed.sh.
