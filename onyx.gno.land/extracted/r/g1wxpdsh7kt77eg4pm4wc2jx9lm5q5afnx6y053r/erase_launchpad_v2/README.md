# Erase Launchpad v2

Fresh start, same economics as v1 (`erase_launchpad`). The display
name stays **Erase Launchpad**; only the on-chain path changes.

- Realm path: `gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/erase_launchpad_v2`
- Package: `erase_launchpad_v2` (v1 is untouched and keeps its 4 tokens)
- Economics identical to v1: virtual reserves 30 GNOT + 1B tokens,
  1% trade fee split 50/50 creator/platform, 0.01 GNOT creation fee.

## What is new vs v1

### 1. Token images (built in — replaces the abandoned `erase_launchpad_meta` registry)
- `CreateToken(name, symbol, description, imageURL)` — fourth
  parameter. Empty string = no image. A non-empty value must be an
  https URL (max 500 chars, no whitespace, no `|`), ending in
  `.png`/`.jpg`/`.jpeg`/`.webp`/`.gif`, or a Vercel Blob URL
  (`*.blob.vercel-storage.com`). SVG is rejected.
- `SetImage(tokenID, imageURL)` / `ClearImage(tokenID)` — creator-only
  (caller must equal the token's stored creator; non-creator calls abort).
- `GetToken` gains field 15: `imageURL` ("" when none). Full field
  order (16 fields):
  `id|name|symbol|description|creator|createdHeight|poolGnot|`
  `tokenReserve|priceMicro|marketCapUgnot|trades|volumeGnot|holders|`
  `creatorFees|priceHistoryCSV|imageURL`

### 2. Trade history (built in)
- Every `Buy` and `Sell` records a trade event in a bounded ring
  buffer (last 100 trades, oldest dropped).
- `RecentTrades()` returns the events newest-first, one
  pipe-delimited line per trade (7 fields):
  `trader|tokenID|side|gnotAmount|tokenAmount|priceMicro|height`
  - `side` is `buy` or `sell`.
  - `gnotAmount` is the ugnot sent for buys, the gross ugnot out
    (before the 1% fee) for sells.
  - `tokenAmount` is the tokens out for buys, the tokens in for sells.
  - `priceMicro` is the price right after the trade; `height` is the
    block height of the trade.

## Verification
- `gno fmt` clean, `gno lint` 0, `gno test` 15/15 pass (12 ported
  from v1 + `TestTokenImage`, `TestRecentTrades`,
  `TestTradeRingBuffer`).
- `e2e/run-e2e-v2.py`: full local-gnodev run, ALL PASS (images,
  creator-only enforcement, RecentTrades exact amounts, and all v1
  economics — buy 1 GNOT → 31,945,788 tokens, sell half → net
  498,004, round trip → 980,100).
- `e2e/seed-and-shoot-v2.py`: seeds a local gnodev for frontend
  screenshots (writes `docs/*-v2.png`).

## Deploy (NOT run — needs the user's session confirmation)
```sh
python3 deploy/deploy-onyx-v2.py
```
It does the addpkg only (gas-wanted 60,000,000, max-deposit
8,000,000 ugnot — package source is 41,463 bytes, so the storage
deposit is roughly 6.6 GNOT at the observed ~160 ugnot/byte), waits
for the gpao oracle to enable it (inert policy; poll gnoweb with a
browser User-Agent), then verifies `TokenCount == 0` and the realm
renders. **No seeding** — the v2 realm launches with zero tokens.
Log: `deploy/deploy-log-v2.json` (v1's log untouched).
