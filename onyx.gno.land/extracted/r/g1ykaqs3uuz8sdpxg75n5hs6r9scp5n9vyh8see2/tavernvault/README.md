# Tavern Vault — a GRC20 savings vault on Gno.land

> **Gnome Tavern Hackathon entry** ([DoraHacks](https://dorahacks.io/hackathon/gnome-tavern/detail) — $40,000 GNOT pool, submit by **18 Dec 2026 01:00 UTC / 08:00 WIB**).
> DeFi is the biggest gap on Gno.land: no AMM, lending, or staking vault is indexed yet. Tavern Vault fills the simplest slot — a savings vault.

Deposit GNOT, receive **TVLT** shares. Shares are always worth the same fraction of the vault, so the vault is a savings account whose interest comes from early-withdraw fees paid by impatient depositors.

- **Deposit** — send `ugnot` with the call, mint TVLT at the current share price (1:1 while the vault is empty).
- **Withdraw** — burn shares from one of your deposits, receive `ugnot` back at the current share price.
- **Time-lock** — each deposit may be locked for N blocks. Withdrawing early costs a **1% fee** that stays in the vault and raises the share price for everyone who remains.
- **Full GRC20** — TVLT is built on the official `gno.land/p/nt/grc20/v0` package (same pattern as the reference `r/demo/defi/foo20` realm): `Transfer` / `Approve` / `TransferFrom` / `BalanceOf` / `TotalSupply`.
- **No admin, no owner, no upgrade keys.** The deployer keeps no privilege over user funds.
- **gnoweb UI, no frontend** — `Render(path)` shows vault stats, share price, recent deposits, a per-user page (`/balance/<g1…>`) and a per-deposit page (`/deposit/<id>`).

## Live deployment

| Item | Value |
|---|---|
| Realm | `gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault` |
| Network | Gno.land testnet **Onyx** (`onyx-1`), `https://rpc.onyx.testnets.gno.land:443` |
| Status | **FUNDED — 100 GNOT (100,000,000 ugnot) verified on-chain 10 Dec 2026 18:23 WIB** (Onyx RPC `bank/balances` → `"100000000ugnot"`). Deploy key funded; deploy pending user go-ahead. |
| Token | Tavern Vault Share (**TVLT**, 6 decimals) |
| Demo video | _TODO — record before 18 Dec 2026_ |
| DoraHacks submission | _TODO — submit before 18 Dec 2026 01:00 UTC_ |

### Deployment status

> **2026-11-27 — NOT YET DEPLOYED. Blocker: the deploy key has 0 ugnot.**
>
> - Faucet attempt (API, 27 Nov ~15:20 WIB): `POST https://faucet.onyx.testnets.gno.land/`
>   `{"jsonrpc":"2.0","id":1,"method":"drip","params":["g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2",100000000]}` →
>   `{"error":{"message":"invalid captcha request","code":-32600}}`. The Onyx faucet
>   requires a solved **hCaptcha** token (site key `85609fa2-6ed6-4fe0-904c-2bae865ab6ec`);
>   it cannot be claimed from the API without one. **Next step (needs a human/browser):**
>   open https://faucet.gno.land → Onyx Faucet → paste the address above → amount 100 → solve
>   the captcha. One claim (100 GNOT) covers the deploy several times over.
> - Balance verified on Onyx (height 1,453,857, 27 Nov): **0 ugnot** — the account does not
>   exist on-chain yet.
> - Deploy readiness was still validated end-to-end without funds: `gnokey maketx addpkg
>   -simulate only` against Onyx reached the chain and failed ONLY at the ante handler
>   (`account ... does not exist`), i.e. packaging, path, and gnomod are accepted.
> - Once funded, run the deploy command in "Deploy to Onyx" below, then wait for the
>   package approver to enable the package (new Onyx packages are parked until approved)
>   and verify at https://testnets.gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault

## Architecture

```
Deposit (ugnot, -send)                Withdraw (deposit id, shares)
        │                                       │
        ▼                                       ▼
┌─────────────────────────────────────────────────────────┐
│ Tavern Vault realm (tavernvault.gno)                    │
│                                                         │
│  shares = amount * totalSupply / totalAssets (or 1:1)   │
│  payout = shares * totalAssets / totalSupply  (- 1%     │
│           early fee if block height < unlock height)    │
│                                                         │
│  state: deposits (avl.Tree id → DepositRecord),         │
│         totalAssets, totalDeposited, totalWithdrawn     │
│  token: grc20.Token + PrivateLedger (mint/burn only     │
│         inside this realm; users get a CallerTeller)    │
└─────────────────────────────────────────────────────────┘
```

**Share price** = `totalAssets * 1_000_000 / totalSupply` (ugnot per share, ×1e6; `1_000_000` means 1:1).

**Why tracked accounting instead of the bank balance?** `totalAssets` is updated explicitly on deposit/withdraw, so share math is deterministic and identical in tests and on-chain. `ugnot` sent to the realm *without* going through `Deposit` (a plain transfer) is not counted in the share price — always use `Deposit`.

**Numbers.** `1 GNOT = 1_000_000 ugnot`. All math is `int64` with overflow-checked helpers (`math/overflow`: `Add64p`/`Sub64p`/`Mul64p` panic on overflow rather than wrapping). Amounts are bounded by the `int64` range; realistic deposits are many orders of magnitude below it.

## Security

- **Payment authentication (the critical one).** `Deposit` accepts **only direct EOA calls**: it requires `cur.Previous().IsUserCall()` before trusting `unsafe.OriginSend()`. An intermediate code realm can attach `-send` and spend the envelope elsewhere, leaving `OriginSend()` describing a phantom payment that would drain the vault — so non-user callers are rejected outright. This is the same guard as the reference `r/demo/defi/atomicswap` realm, and the rule in the Gno repo's `AGENTS.md` (guard must be `IsUserCall()`, not `IsUser()`, because `IsUser()` also accepts `maketx run` ephemeral realms).
- **`OriginSend` is never used for authentication** — only to measure the payment. The depositor is always `cur.Previous().Address()`.
- **Checks-effects-interactions in `Withdraw`**: deposit bookkeeping is updated and shares are burned *before* any coins move. Gno realms are single-threaded, but the ordering is kept defensive anyway.
- **No privileged roles.** No owner/admin functions exist, so there is nothing to rug or lose the keys to.
- **Amount validation.** Deposits require exactly one coin in the send envelope, denom `ugnot`, amount > 0. Withdrawals require `shares > 0`, caller == deposit owner, and `shares <= remaining shares` in that deposit.
- **Events.** Every deposit/withdrawal emits a `Deposit`/`Withdraw` event (plus the standard GRC20 `Transfer` events from mint/burn), so an indexer can reconstruct all vault activity.
- **Render input.** The per-user page sanitizes the URL-derived address with `sanitize.InlineText` (`gno.land/p/nt/markdown/sanitize/v0`) before embedding it in Markdown; other addresses shown come from on-chain state.
- **Not audited.** Testnet demo code for a hackathon. Do not deploy it with real value without a review.

## Run locally

Prerequisites: `gno` toolchain v1.8.0 (`gno`, `gnokey`, `gnodev` in `~/.gno/bin`) and Go 1.25+.

```bash
export PATH=$HOME/.gno/bin:/usr/local/go/bin:$PATH
export GNOROOT=$HOME/.gno/src   # path to a gnolang/gno checkout (only needed
                                 # if your toolchain was built elsewhere)

cd tavernvault
gno fmt ./...
gno lint ./...
gno test .            # 8 tests, all must pass
```

> **Sandbox note (this VM only).** The `gno` binary is statically linked, so it ignores the egress proxy env vars and `gno mod download` fails against `https://rpc.gno.land:443` (TLS handshake error). Workaround used here: the needed `gno.land/p/nt/*` packages (v1.8.0, same code as on-chain) were copied into the local module cache `~/.config/gno/pkg/mod/` with their marker files (see `docs/dev-setup.md` if present, or `scripts/`). On a normal machine `gno mod download` just works and no workaround is needed.

### Local devnet smoke test

```bash
gnodev local . -home ~/.config/gno-tavern-vault   # funds the key in that keybase
# open http://localhost:8888/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault

# deposit 1 GNOT (no lock); note gas-wanted must be ~10M on first call
gnokey maketx call -pkgpath gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault \
  -func Deposit -send 1000000ugnot -args 0 \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid dev -remote http://localhost:26657 tavernvault

# withdraw it again (deposit id 1, 1,000,000 shares)
gnokey maketx call -pkgpath gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault \
  -func Withdraw -args 1 -args 1000000 \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid dev -remote http://localhost:26657 tavernvault
```

Verified on this machine (27 Nov 2026, `gnodev` devnet): deposit 1,000,000 ugnot → 1,000,000 TVLT; locked deposit 500,000 ugnot → early withdraw paid **495,000** (1% fee); remaining holder's full withdraw paid **1,005,000** (fee accrual). See `docs/devnet-smoke-test.md` for the full transcript.

## Deploy to Onyx

```bash
export PATH=$HOME/.gno/bin:/usr/local/go/bin:$PATH
# 1. Fund the deploy key from https://faucet.gno.land (Onyx network).
#    The deploy key lives in ~/.config/gno-tavern-vault (0600, mnemonic + password
#    stored there; never printed or committed).
# 2. Check the balance:
gnokey query bank/balances/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2 \
  -remote https://rpc.onyx.testnets.gno.land:443
# 3. Deploy (storage deposit is ~100 ugnot/byte of code+state):
gnokey -home ~/.config/gno-tavern-vault maketx addpkg \
  -pkgpath gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault \
  -pkgdir . \
  -gas-fee 10000ugnot -gas-wanted 10000000 -max-deposit 1000000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  tavernvault
# 4. Wait for the package approver to enable the package, then verify at
#    https://testnets.gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault
```

> **Note:** new packages on Onyx are parked until a package approver enables them — deploy well before the deadline and expect a wait. The faucet is rate-limited per address.

## Demo script (for the video)

1. Open the realm page on testnet; show vault assets `0`, share price `1:1`, no deposits.
2. Deposit `1 GNOT` (`-send 1000000ugnot -args 0`) → 1,000,000 TVLT, deposit #1.
3. Deposit `0.5 GNOT` locked 100 blocks (`-args 100`) → deposit #2.
4. Early-withdraw deposit #2 → **495,000 ugnot** back (1% fee stays in the vault).
5. Withdraw deposit #1 → **1,005,000 ugnot** back (fee accrual: the patient depositor profits).
6. Show the updated Render page + the `Deposit`/`Withdraw` events.

## Files

| File | What it is |
|---|---|
| `tavernvault.gno` | The realm: Deposit / Withdraw / GRC20 TVLT / Render |
| `tavernvault_test.gno` | 8 tests: deposit pricing, rejections, withdraw, share-price math, time-lock + early fee, GRC20 transfers, Render |
| `gnomod.toml` | Module `gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault`, gno 0.9 |
| `README.md` | This file |
| `LICENSE` | MIT |
| `rpc-proxy.py` | Dev helper (this VM only): forwards the toolchain's RPC calls through the egress proxy |
| `docs/devnet-smoke-test.md` | Full transcript of the local devnet end-to-end test |

## References

- GRC20 reference implementation: `gno.land/p/nt/grc20/v0` and the `r/demo/defi/foo20` realm in [gnolang/gno](https://github.com/gnolang/gno) (v1.8.0).
- Payment guard pattern: `r/demo/defi/atomicswap` in the same repo.
- Docs: https://docs.gno.land/builders/getting-started/ · https://docs.gno.land/builders/quickstart/
- Faucet: https://faucet.gno.land
- Hackathon: https://dorahacks.io/hackathon/gnome-tavern/detail

## License

MIT — see `LICENSE`.
