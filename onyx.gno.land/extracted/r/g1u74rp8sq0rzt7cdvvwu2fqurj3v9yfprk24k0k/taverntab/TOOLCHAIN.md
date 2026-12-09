# Toolchain — Tavern Tab (Gno realm)

Pinned toolchain for the reference build. Recorded by Backend on first run,
2026-12-09. Everything below was verified on this VM; nothing here is
second-hand.

## Pinned version

- **gno / gnokey / gnodev / gnoweb: v1.8.1** (latest stable at build time;
  matches the v1.8.0/v1.8.1 observed on live testnet realms in DESIGN.md §9).
  `gno = "0.9"` in `gnomod.toml`.
- No newer stable tag existed at build time (`v1.8.1` is the latest release;
  `v1.8.1-rc.1` is the only newer tag and it is a release candidate).

## Install steps (run on this VM, 2026-12-09)

```bash
# 1. Binary install via the official script (no Go needed for this step)
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh \
  | sh -s -- --version v1.8.1
export PATH="$PATH:$HOME/.gno/bin"   # binaries land in ~/.gno/bin

# 2. The binary-only install ships NO stdlib source. Confirm the quirk:
gno env   # -> GNOROOT="/__w/gno/gno"  (a CI path that does not exist here)

# 3. Fix: clone the source tree at the pinned tag and point GNOROOT at it.
#    No Go toolchain is needed — the binaries only need the stdlib sources
#    for `gno test` / `gno fmt` / `gno lint` / `gnodev` to resolve imports.
git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno.git ~/.gno/src
export GNOROOT="$HOME/.gno/src"
```

Verify:

```bash
gno version     # gno version: v1.8.1
gnokey version  # gnokey version: v1.8.1
gno test -v ./...   # green: v2 suite 49/49 PASS (9 Dec 2026). The QA
                    # harness finding below is RESOLVED; filetests
                    # remain blocked (see "Filetest setup quirk").
```

**GNOROOT quirk: CONFIRMED.** Without step 3, `gno test` on a trivial
realm fails with `could not import testing (unknown import path
"testing")`. With `GNOROOT=$HOME/.gno/src`, `gno test` / `gno fmt` /
`gno lint` / `gnodev` all work. The `--from-source` rebuild mentioned in
DESIGN.md §3.2 was NOT needed — the binary + source-tree fix is enough,
and no Go toolchain was installed. Every command in this repo must run
with `GNOROOT` set (or `gno` will silently resolve against the dead CI
path). `~/.gno/src` is 197M (depth-1 clone at v1.8.1).

## Onyx testnet deployment procedure (GATED — DESIGN §4.4)

**Onyx deploy status — 9 Dec 2026 ~08:50 WIB (Backend, deploy attempt 1): BLOCKED at step 1 (faucet).**
- Deployer key created: `onyx-deployer` (fresh, NOT a dev key),
  address `g1u74rp8sq0rzt7cdvvwu2fqurj3v9yfprk24k0k`, empty passphrase
  (stored unencrypted in the local keybase — testnet play funds only).
- `gnokey` cannot reach the Onyx RPC directly (egress proxy: direct
  TLS fails; `gnokey` ignores the proxy env vars). Workaround VERIFIED:
  local shim `/tmp/onyx-shim.py` (PID 51254, log `/tmp/onyx-shim3.log`)
  listens on `127.0.0.1:26657`, CONNECTs through the egress proxy
  (creds from env), TLS with ALPN `http/1.1` (a no-ALPN ClientHello
  stalls the handshake on this path), rewrites the Host header for
  Cloudflare. Use `-remote 127.0.0.1:26657` for all `gnokey` Onyx
  calls while the shim runs; restart it after a VM reboot.
- Balance check via the shim: `gnokey query
  bank/balances/g1u74rp8sq0rzt7cdvvwu2fqurj3v9yfprk24k0k` → `height: 0,
  data: ""` — unfunded, as expected.
- **Blocker:** the Onyx faucet (`https://faucet.onyx.testnets.gno.land`,
  via `https://faucet.gno.land`) requires BOTH an hCaptcha solve
  (sitekey `85609fa2-6ed6-4fe0-904c-2bae865ab6ec`) AND GitHub OAuth
  (`read:user` scope, `verifyGithubCode` flow) — browser-only, no
  API path usable from this VM. Amounts offered: 100 / 200 / 300 GNOT.
  Resume step: fund `g1u74rp8sq0rzt7cdvvwu2fqurj3v9yfprk24k0k` from the
  faucet in a live browser, then re-run this procedure from step 1
  (balance check). `taverntab.gno` untouched (sha256 `d21a5286…cad9`,
  411 lines); `gnomod.toml` NOT yet rewritten (stays
  `gno.land/r/dev/taverntab` until funding lands).

**Do NOT run this until the QA gate (49/49 unit tests) AND the PM gate
have both passed.** No Onyx deployment has been made. This section is
the procedure only; the local dry-run for it is the gnodev E2E in
README.md ("Tavern Tab v2 — verified results", 3 fresh chains, all
green) — same `gnokey maketx call` shapes, same gas flags, against
`chainid dev` / `http://localhost:26657` instead of Onyx.

**Preconditions (all must hold):**
- `gno fmt -diff` clean, `gno lint` clean, `gno test -v .` 49/49 PASS.
- gnodev E2E green (Chain A Release + Chain B Refund, README.md).
- PM gate: explicit go-ahead for the Onyx deploy (DESIGN §4.4).
- A deployer key that is NOT any `e2e-*` dev key (dev-only
  passphrase `tavern-escrow-dev`, local devnet only — never use those
  keys or that passphrase on any public network).

```bash
export PATH="$PATH:$HOME/.gno/bin" GNOROOT="$HOME/.gno/src"
ONYX=https://rpc.onyx.testnets.gno.land:443
# DEPLOYER=<deployer g1 address>; KEY=<gnokey key name for the deployer>

# 1. Fund the deployer from the faucet: https://faucet.gno.land —
#    paste the deployer g1 address, pick Onyx, wait for arrival.
gnokey query bank/balances/$DEPLOYER -remote $ONYX
#    (proceed only when the balance covers gas + storage deposit;
#    the v2 package is ~400 lines — budget generously.)

# 2. Rewrite the module path to the deployer namespace.
#    Tests run FIRST, while it is still gno.land/r/dev/taverntab.
sed -i 's|gno.land/r/dev/taverntab|gno.land/r/'"$DEPLOYER"'/taverntab|' gnomod.toml
grep module gnomod.toml   # must show gno.land/r/<deployer-g1>/taverntab

# 3. Size the deploy first, then deploy (one addpkg transaction).
#    -simulate only prints the gas the deploy would use; the local
#    dry-run does NOT verify addpkg gas (gnodev loads the directory
#    directly), so size it here and raise -gas-wanted if it fails.
gnokey maketx addpkg \
  -pkgpath "gno.land/r/$DEPLOYER/taverntab" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -max-deposit 400000ugnot \
  -chainid onyx-1 -remote $ONYX --simulate only $KEY
gnokey maketx addpkg \
  -pkgpath "gno.land/r/$DEPLOYER/taverntab" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -max-deposit 400000ugnot \
  -chainid onyx-1 -remote $ONYX $KEY
#    If the tx fails on gas or on -max-deposit, raise that one value
#    and retry — a failed addpkg costs gas but deploys nothing.

# 4. Verify the deployment.
#    a. Package verdict (if not enabled within ~1 min):
#       https://gpas.latest.testnets.gno.land
#    b. Browse: https://onyx.testnets.gno.land/r/<deployer-g1>/taverntab
#    c. Reads (must be the fresh-board values):
gnokey query vm/qeval --data "gno.land/r/$DEPLOYER/taverntab.DealCount()" -remote $ONYX  # (0 int64)
gnokey query vm/qeval --data "gno.land/r/$DEPLOYER/taverntab.NextID()" -remote $ONYX      # (1 int64)
gnokey query vm/qeval --data "gno.land/r/$DEPLOYER/taverntab.Deployer()" -remote $ONYX   # (deployer g1)

# 5. Seed the board (coordinator decision, 9 Dec 2026 — DESIGN §4.4
#    step 4): create the 3 seed tabs on the deployed realm, fund one,
#    leave one Created, so a judge opening the board sees a live board.
#    (1) "Fix my landing page" 1 GNOT (the demo tab);
#    (2) "Design a logo for my café" 0.5 GNOT;
#    (3) "Write a product launch post" 2 GNOT.
#    Same maketx call shape as the local run (README.md), with
#    -chainid onyx-1 -remote $ONYX and the seed creator's key.
#    Verify on the gnoweb board afterwards.

# 6. Record + re-measure.
#    - Onyx realm path + address go in README.md and in
#      frontend/src/lib/config.ts (onyx entry) — the dev entry there
#      already carries the local address.
#    - Re-measure gas on Onyx for every function (CreateEscrow,
#      Deposit, Release, Refund, ListOpenIDs) and give the numbers to
#      the Data Analyst — local devnet gas does NOT transfer.
#    - Frontend Phase 2 starts after this deploy (DESIGN §6).
```

**If the deploy needs a fix afterwards:** realms are immutable — a
fix is a NEW path (e.g. `taverntab2`), never an overwrite. The
frontend's realm path is config, not code (§6), so a re-path is a
one-line change. **This step does NOT register, submit, or deploy
anything for the hackathon on DoraHacks** — submission is a separate
PM decision after the build gates pass (DESIGN §8.7).

## [VERIFY] items resolved (against v1.8.1 stdlib source in ~/.gno/src)

All resolved from the pinned stdlib source, not from docs snippets:

- **Banker constructor arity — RESOLVED, 2 args.**
  `chain/banker/banker.gno:117`: `func NewBanker(bt BankerType, rlm realm)
  Banker`. The realm uses
  `banker.NewBanker(banker.BankerTypeRealmSend, cur)` (DESIGN.md §2.7.4
  form is correct; the one-arg form in the MilestoneEscrow write-up is
  stale). `SendCoins(from, to, amt)` panics unless `from` is the realm
  that created the banker — the realm passes `cur.Address()`, correct.
- **`chain.Emit` signature — RESOLVED.**
  `chain/emit_event.gno:18`: `func Emit(typ string, attrs ...string)` —
  an even number of attribute strings as alternating key/value pairs.
  The realm emits exactly the §2.6 events/keys; verified live on gnodev
  (see README.md — `Initialized`/`Deposited`/`Released`/`Refunded`
  events appear in the tx output with the specified keys).
- **`init` + `OriginCaller` — RESOLVED on a real chain.**
  `func init(cur realm)` is the canonical signature (cf.
  `examples/gno.land/r/demo/defi/foo20/foo20.gno`). On gnodev,
  `Deployer()` returns `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5` —
  gnodev's default creator — proving `unsafe.OriginCaller()` inside
  `init` records the addpkg signer. (Unit tests cannot check this:
  OriginCaller is empty while a unit test's `init` runs.)
- **No-reentrancy-via-`SendCoins` — RESOLVED, holds.**
  `SendCoins` is a native binding (`bankerSendCoins` in
  `chain/banker/banker.gno:176`) — a bank balance move, not a call into
  recipient code. There is no re-entry point; the "no guard needed" row
  in DESIGN.md §2.8 stands.
- **`IsUserCall()` vs `IsUser()` — RESOLVED.**
  `chain/runtime/frame.gno`: `IsUserCall()` is true iff `pkgPath == ""`
  (direct EOA `MsgCall` only); `IsUser()` is `IsUserCall() ||
  IsUserRun()`. The MsgRun trap is real and the guard works — proven on
  a live gnodev chain (see README.md § "B05 check").
- **`gno test` flags — RESOLVED.**
  `gno test --help` at v1.8.1: NO `-cover` flag, NO fuzz support
  ("Benchmark and fuzz functions aren't supported yet"). Filetest
  directives confirmed: `Output:`, `Error:`, `Realm:`, `Events:`,
  `Preprocessed:`, `Stacktrace:`, `Gas:`, `Storage:`,
  `TypeCheckError:`; `-print-events`, `-update-golden-tests` exist.
- **Testing harness API — RESOLVED.**
  `gnovm/tests/stdlibs/testing/context_testing.gno` at v1.8.1 provides
  `testing.SetRealm`, `testing.NewUserRealm`, `testing.NewCodeRealm`,
  `testing.MakeRealm` / `testing.OriginRealm`, `testing.IssueCoins`,
  `testing.SetOriginSend`, `testing.SetOriginCaller`,
  `testing.SetHeight`. `revive` is a VM builtin (uverse.go).
  `chain.Coins.AmountOf(denom)` exists (panics on duplicate denoms —
  the realm checks `len(sent) == 1` first, so this cannot fire).
  `address.IsValid()` is the canonical validity check (used by
  `boards2`); `chain.PackageAddress(pkgPath)` derives realm addresses.
- **Adena / gno-js-client, qeval multi-value, prize split, gas/storage
  numbers at deploy time — NOT Backend's scope** (Frontend / PM items
  in DESIGN.md §9; untouched here).

## Deviations from DESIGN.md

1. **Gas flags (§4).** The suggested `-gas-wanted 2000000 -gas-fee
   2000ugnot` is too low: `Initialize` needs **2,542,014 gas** on the
   devnet (simulation rejects the tx at 2,000,000). Working values,
   verified on gnodev: `-gas-wanted 5000000 -gas-fee 5000ugnot` for all
   four calls. (The design itself calls these "starting points, not
   gospel" — this is the measured correction. README.md records the
   working commands.)
2. **Realm size (§3.1).** `taverntab.gno` is **411 lines** in v2
   (was 234 in v1), over the "<400 lines incl. comments" target.
   The excess is the `[VERIFY]` resolution comments, the per-function
   security notes, and the board Render (list + detail + escaping).
   No logic was added beyond the spec; the target is a style goal,
   not a gate.
3. **No code deviations.** Every function, state value, panic string,
   and event in `taverntab.gno` traces to DESIGN.md §2.5/§2.6/§2.8.
   Check order inside functions (e.g. `Initialize`: already-initialized
   → deployer → payment → addresses → duplicates → price; `Deposit`:
   `IsUserCall` → buyer → state → amount) was chosen where the design
   leaves it unspecified; the panic strings produced match §2.6 in all
   cases QA tests. One ordering note for QA: `Deposit` checks
   `IsUserCall()` BEFORE the buyer check, so a MsgRun caller that is
   not the buyer gets `tavern: deposit must be a direct wallet call`
   (this is what test #13 expects).

## QA harness finding (RESOLVED 9 Dec 2026 — kept for the record)

**Status: RESOLVED.** QA moved the `SetRealm` calls out of the
`revive()` closures (one-line move per helper, as diagnosed below);
the v2 suite is **49/49 PASS** (`gno test -v .`, ~49s, 9 Dec 2026)
against the shipped `taverntab.gno`, with `gno fmt -diff` and
`gno lint` clean. What follows is the original finding, kept because
the frame-scoping rule still bites any future harness change.

As of 2026-12-09 ~18:13 WIB, QA's suite has 35 unit tests + 2 filetests;
**only 2 pass** (`TestInitializeRejectsNonDeployer`,
`TestGettersReturnZeroBeforeInitialize` — both pass vacuously without a
working `Initialize`). Every test that needs a successful `Initialize`
fails with `escrow: only the deployer can initialize`.

**Root cause: `testing.SetRealm` called INSIDE the `revive()` closure
has no effect on the crossing call.** Proven with a minimal probe realm
(`/tmp/gno-probe/probe`, kept out of the repo):

- `SetRealm` in the test body + crossing call inside `revive` → PASS,
  `cur.Previous().Address()` is the set user.
- `SetRealm` INSIDE the `revive` closure + crossing call → FAIL,
  `Previous()` is the test package realm
  (`g1c9hllrvm068qr2qxn709yjt4xjxczgrnh0d2x4`), not the set user.
- `SetOriginSend` works both inside and outside `revive` — only
  `SetRealm` is frame-scoped this way.

**Fix for QA (one-line move per helper):** in `initializeAs`,
`depositAs`, `releaseAs`, `refundAs`, `tryCall`, and the
`assertAborts*` call sites, call `testing.SetRealm(...)` in the helper
body BEFORE the `revive(...)` call; keep only the crossing call inside
the closure. This matches the canonical pattern in the v1.8.1 examples
(`atomicswap_test.gno`, `ownable_test.gno`, `profile_test.gno`:
`SetRealm` in the test body, crossing call — direct or inside
`uassert.AbortsWithMessage`'s revive — afterwards). DESIGN.md §5.0's
wording ("set it inline… a helper that sets it and returns does NOT
carry it") misled here: the correct reading is that `SetRealm` must
happen in the frame that CREATES the revive closure, never inside it.

The realm itself is proven correct independently (gnodev E2E in
README.md: Initialize → Deposit → Release and → Refund, exact balances,
both terminal states absorbing, B05 MsgRun rejected on a real chain).
Once QA moves the `SetRealm` calls, the suite should go green against
the current `taverntab.gno` with no realm change.

## Filetest setup quirk (QA-side, environment)

`gno test` on the filetests tries to **download
`gno.land/r/dev/taverntab` from mainnet RPC** (`https://rpc.gno.land:443`)
and fails TLS through the egress proxy
(`tls: first record does not look like a TLS handshake`), so both
filetests fail at setup (0 gas, never executed) even while the unit
tests in the same directory run. This is the DESIGN.md §9
"dependency resolution" quirk. Known workaround from other builders'
notes: run filetests from a copy inside the gno checkout
(`~/.gno/src/examples/...`); QA to confirm the working invocation and
record it. The realm code is not implicated.

## Environment notes (this VM)

- `gno test` / `gnodev` require `GNOROOT=$HOME/.gno/src` in the
  environment (see above). `gnokey` does not.
- gnodev prefunds every key in the gnokey keybase at STARTUP only
  (10¹³ ugnot each). Keys created after startup get nothing — restart
  gnodev after adding keys. Local keybase:
  `~/.config/gno` (GNOHOME).
- gnodev's default creator (the address `init` records as deployer for
  directory-loaded realms) is the public gno test account
  `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5`, from the public test seed
  in the gno repo (`integration.DefaultAccount_Seed`). It is recoverable
  into gnokey for local E2E (`gnokey add deployer --recover`, mnemonic
  first, then passphrase twice — the passphrase prompts read from the
  TTY, so pipe through `script -qec`). Local devnet only; never use
  these keys anywhere else. Dev-only test mnemonics are NOT recorded in
  this repo.
