# Tavern Payout Board

An escrow job board realm on **Gno.land**, built for the **Gnome Tavern Hackathon** (DoraHacks, submissions close 18 Dec 2026 01:00 UTC).

Freelancers lose money when payment depends on trust: work first, hope the client pays. Tavern Payout Board flips that. The poster locks GNOT in escrow **before** work starts, a worker claims the job and submits proof, and the poster releases the escrow on-chain. If the deadline passes with no completed work, the poster refunds. Nobody has to trust anybody's promise to pay.

## How it works

1. **PostJob(title, details, durationHours)** with `-send <amount>ugnot` — creates a job and locks the escrow in the realm. Only direct user calls (`maketx call`) are accepted, so the escrow receipt can never be faked by an intermediate realm.
2. **ClaimJob(id)** — a worker claims an open job. The poster cannot claim their own job.
3. **SubmitProof(id, proof)** — only the claimed worker can submit proof (URL/text).
4. **ReleasePay(id)** — only the poster, only after proof: escrow moves to the worker.
5. **Refund(id)** — poster reclaims escrow after the deadline (open/claimed jobs), or 7 days after deadline for submitted jobs, so neither side can lock funds forever by going silent.

`Render("")` shows the board (latest 20 jobs, totals); `Render("<id>")` shows one job. User text is markdown-sanitized.

## Security notes

- Payment entry point guarded by `cur.Previous().IsUserCall()` (not `IsUser()`), per Gno effective-gno guidance on `OriginSend`.
- Escrow amount is taken from the actual sent coins (`unsafe.OriginSend()`), never from a caller-supplied number.
- State machine is one-way: open → claimed → submitted → paid, or → refunded. Settled jobs cannot move funds again.
- Funds only ever move to the recorded worker (release) or recorded poster (refund).

## Run the tests

Requires the Gno toolchain v1.8.1 (`gno`, `gnokey`) and a Gno source checkout for stdlib resolution:

```bash
cp -r payoutboard $GNOROOT/examples/gno.land/r/elguse/payoutboard
cd $GNOROOT/examples/gno.land/r/elguse/payoutboard
gno test -v .
```

## Deploy to Onyx testnet

Chain ID `onyx-1`, RPC `https://rpc.onyx.testnets.gno.land:443`, faucet https://faucet.gno.land (hCaptcha).

```bash
gnokey add tavernkeeper            # keep the mnemonic private
# fund the address from the faucet, then set module path in gnomod.toml
# to gno.land/r/<your-g1-address>/payoutboard and re-run gno test
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/payoutboard" \
  -pkgdir . \
  -gas-wanted <from -simulate only> -gas-fee <N>ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  tavernkeeper
```

A realm cannot be redeployed at the same path — deploy only after tests are green.

## Demo flow

```bash
# poster locks 5 GNOT escrow
gnokey maketx call -pkgpath gno.land/r/<addr>/payoutboard -func PostJob \
  -args "Write docs" -args "README for our realm" -args 72 \
  -send 5000000ugnot -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 poster
# worker claims + submits proof
gnokey maketx call -pkgpath gno.land/r/<addr>/payoutboard -func ClaimJob -args 1 ... worker
gnokey maketx call -pkgpath gno.land/r/<addr>/payoutboard -func SubmitProof \
  -args 1 -args "https://example.com/proof" ... worker
# poster releases pay
gnokey maketx call -pkgpath gno.land/r/<addr>/payoutboard -func ReleasePay -args 1 ... poster
```

## Roadmap (retention phase)

- Mainnet deploy after the hackathon (needs GNOT for storage deposit + gas).
- Multi-milestone escrow (split release per deliverable).
- Dispute window with a neutral arbiter chosen at post time.
- GRC20 token escrow alongside native ugnot.

Built by Bambang Purwanto (Semarang, Indonesia) — solo. MIT licensed.
