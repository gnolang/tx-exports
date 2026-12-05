# Stampbook

**Loyalty stamp cards for small merchants, recorded on-chain.**

Paper stamp cards get lost, soaked, and forged. Stampbook moves the card
into a Gno.land realm: a food stall or small shop creates a program
("collect 9 stamps, get 1 free portion"), hands customers one-time stamp
codes, and the realm keeps tamper-evident progress and reward vouchers.
No token, no escrow, no custody of funds — the realm is only the record.

Built for the Gnome Tavern Hackathon (Gno.land, DoraHacks). Target network:
Gno.land testnet Onyx (`onyx-1`).

**Deployed on Onyx** (4 Dec 2026, block 1615982, tx
`fzubycAmEgk4DWoApg9GaMLtJqtyT1ZEsZlYyAp8ouU=`):

- Package: `gno.land/r/g1fep7q0v3czjvtl06gucffjaztyy7mgsfay0ttx/stampbook`
- Live: https://onyx.testnets.gno.land/r/g1fep7q0v3czjvtl06gucffjaztyy7mgsfay0ttx/stampbook
- GPAS package check: passed.

## How it works

1. **Merchant creates a program** — `CreateProgram(name, rewardDesc,
   threshold, dailyCap, programDays, voucherDays)`. Example: threshold 9,
   daily cap 2, program open 365 days, vouchers valid 30 days.
2. **Merchant generates stamp codes** locally with
   `scripts/generate_codes.py <programID> <count>`. It prints customer
   secrets plus a `hashesCSV`. Only hashes go on-chain:
   `sha256("stampbook:<programID>:<secret>")` as lowercase hex.
3. **Merchant registers the batch** — `RegisterCodes(programID, hashesCSV,
   codeDays)` (max 50 codes per batch; duplicates and malformed hashes
   reject the whole batch).
4. **Customer claims a stamp** — `ClaimStamp(programID, secret)`. The code
   is marked used exactly once. Daily caps are checked before the code is
   consumed, so hitting the cap never burns a code.
5. **Threshold reached → voucher issued** automatically, progress resets by
   the threshold. Vouchers are non-transferable and expire.
6. **Merchant redeems** — `RedeemVoucher(voucherID)`, merchant only,
   exactly once.

Public pages are rendered by the realm itself on gnoweb: index (all
programs), `program/<id>`, `customer/<address>` (stamp card), and
`voucher/<id>`. Machine-readable getters: `GetProgram`, `GetProgress`,
`GetVoucher`, `Stats`, plus `HashSecret` for verification.

## Security model and honest limits

- **Secrets are bearer credentials.** Anyone who learns a stamp secret can
  claim that stamp. Keep generated secrets private, hand out one per
  purchase (receipt printout, QR code), and never publish the list.
- **Only hashes are on-chain**, domain-separated by program ID, so a code
  for one program cannot be replayed in another, and the chain never sees
  unused secrets.
- **Replay, double-redeem, merchant self-claim, unauthorized
  pause/register/redeem, duplicate hashes, and daily-cap abuse are all
  rejected** and covered by tests.
- **No custody:** the realm holds no coins and issues no token, so there is
  no fund-loss surface. Mutating calls need no coin-envelope guard.
- **The reward itself is off-chain.** The realm proves a voucher is valid
  and unredeemed; it cannot force a merchant to hand over the free portion.
  A merchant can also pause a program — customers should prefer merchants
  they trust, same as paper cards, but now the record is public.
- Progress and vouchers are tied to the customer's address and cannot be
  transferred.

## Run the tests

Requires the Gno toolchain v1.8.0 (see https://docs.gno.land/builders/install/).
If the precompiled binaries cannot find their stdlibs, point `GNOROOT` at a
matching v1.8.0 source checkout.

```bash
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/.gno/src"
gno fmt ./...
gno lint ./...
gno test ./...        # 11 tests
python3 scripts/generate_codes.py --self-test
gnodev .              # local devnet + gnoweb at http://127.0.0.1:8888
```

## Deploy to Onyx testnet (browser wallet)

Deployment is done by the project owner from their own browser wallet:

1. Install the Adena wallet extension and create/import an account. Keep the
   seed phrase offline; never paste it into chat or a website.
2. Get free test GNOT from https://faucet.gno.land (select the Onyx
   testnet; a captcha may be required).
3. In `gnomod.toml`, replace the placeholder module path
   `gno.land/r/stampbook/stampbook` with your address namespace:
   `gno.land/r/<your-g1-address>/stampbook`.
4. Open the Gno Playground (https://play.gno.land), load `stampbook.gno`
   with the updated module path, connect Adena on Onyx, and deploy.
   (Alternative: `gnokey maketx addpkg -pkgpath
   "gno.land/r/<your-g1-address>/stampbook" -pkgdir . -gas-fee 5000ugnot
   -gas-wanted 5000000 -chainid onyx-1 -remote
   https://rpc.onyx.testnets.gno.land:443 <key>`.)
5. Wait a few seconds for package activation; if refused, check
   https://gpas.latest.testnets.gno.land by exact package path.
6. Verify at `https://latest.testnets.gno.land/r/<your-g1-address>/stampbook`
   and run the demo flow below.

## Demo flow

See [DEMO.md](DEMO.md) for the ~2 minute script: create program →
register codes → claim to threshold → voucher issued → redeem → replay and
double-redeem rejected.

## Roadmap

- QR-code claim links for customers without a wallet app open.
- Merchant dashboard with per-program stats and code-batch management.
- Optional GNOT-funded reward pool for merchants who want on-chain rewards.
- Mainnet deployment with real stall pilots.
