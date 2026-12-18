# Countersign realm

Escrow that pays when the documents agree — and proves why it refused when
they don't. A Gno.land realm, deployed on the Onyx testnet (chain `onyx-1`).

- Package: `gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2`
- Live page: https://onyx.testnets.gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2
- Toolchain: Gno v1.8.1 (the brief's `std.*` APIs do not exist in v1.8.1;
  the realm uses `chain/banker`, `chain/runtime`, `chain/runtime/unsafe`,
  and `chain.Emit` instead)
- v2 (2026-12-12): `Release` is called by the seller, who submits their
  document hash and claims payment on a match. v1 had the buyer submit
  both hashes. Deploy tx `m4QMoWUDYNvRtlt3cQ3GNsoTWUA/pYH9RscoiP8DIyY=`
  @1793008; see `docs/evidence/m4-testnet.md` for the live deals.

## Methods

Four methods only. Money is 6-decimal `ugnot`; expiry is block height, never
timestamps. `Open`, `Release`, and `Refund` must be called with
`gnokey maketx call` (the realm rejects anything that is not a user call).

### Open — lock funds and submit the buyer's hash

```go
func Open(cur realm, seller address, buyerHash string, expiryBlocks int64)
```

```bash
gnokey maketx call KEY -pkgpath gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2 \
  -func Open -args "g1seller" -args "<64 lowercase hex>" -args "86400" \
  -send "5000000ugnot" -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -broadcast -chainid onyx-1
```

`buyerHash` must be 64 lowercase hex characters. `expiryBlocks` must be
1–2,592,000. The seller cannot be the buyer. Funds come from the coins sent
with the call, never from a parameter. Emits `DealOpened`.

### Release — pay the seller, or record a refusal

```go
func Release(cur realm, id uint64, sellerHash string) string
```

```bash
gnokey maketx call KEY -pkgpath gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2 \
  -func Release -args "1" -args "<64 lowercase hex>" \
  -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -broadcast -chainid onyx-1
```

Only the seller can release. On an exact match it pays the seller and returns
`"released"`. On a mismatch it records the seller hash and the first
differing byte on the deal, emits `ReleaseRefused`, and returns
`"hashes differ at byte N"`.

The refusal is a **return value, not an error**, by design. The first version
of this realm recorded the refusal and then panicked; that passed `gno test`
but was proven wrong on Onyx on 2026-12-10: a panicking transaction has its
writes reverted by the chain, so the refused release left the deal untouched
(still `Awaiting`, seller hash "not submitted"). A transaction that fails
cannot record why it failed, so a refusal is now an ordinary successful
transaction. See `docs/evidence/m4-testnet.md` for the proof.

### Refund — return the funds after expiry

```go
func Refund(cur realm, id uint64)
```

```bash
gnokey maketx call KEY -pkgpath gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2 \
  -func Refund -args "1" \
  -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -broadcast -chainid onyx-1
```

Only the buyer, only after the expiry height has passed, only on a deal that
is not already released or refunded. Emits `DealRefunded`.

### Render — read the realm, no wallet needed

```go
func Render(path string) string
```

```bash
gnokey query vm/qrender \
  -data "gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2:/" \
  -remote https://rpc.onyx.testnets.gno.land:443
```

`/` lists the deals (newest first, at most ten), `/deal/<id>` shows one deal
with both hashes, `/docs` is the method reference. Everything is public.

## Gas

Deploying the realm uses ~43M gas: deploy with
`-gas-fee 100000ugnot -gas-wanted 50000000` (the 5M in the getting-started
docs fails). Calls use `-gas-fee 1000000ugnot -gas-wanted 5000000`. A fresh
package takes ~2 minutes to become queryable after the deploy transaction.

## Tests

```bash
gno test ./...   # 23 tests: firstDiff, Open, Release, Refund, Render
gno fmt -diff .
gno lint ./...
```
