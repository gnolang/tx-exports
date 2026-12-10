# BuildProof

**Verifiable proof-of-creation and version history for digital work, powered by Gno.land.**

BuildProof lets a creator publish a SHA-256 fingerprint of a work to a Gno.land realm. The realm records the transaction's originating wallet address, a human-readable title, a reference URL, the fingerprint, version number, and block height. Later versions append new records instead of overwriting the original.

## Why BuildProof

A file can be copied, renamed, or moved. A cryptographic digest gives it a stable fingerprint: if even one byte changes, its SHA-256 digest changes. Publishing that digest on-chain creates a public commitment associated with the signing wallet and the chain height.

BuildProof is an evidence and provenance tool. It does **not** independently establish legal ownership, prove that the submitter created the work, verify the contents of a URL, or replace copyright registration. A blockchain record proves that a wallet submitted a particular digest and metadata at a particular chain height.

## Current implementation

- Gno realm for registering works.
- SHA-256 digest format validation (64 hexadecimal characters).
- Originating signer captured by the realm; the client cannot choose the creator address.
- Creator-only version append operation.
- Public record lookup and realm rendering.
- Browser UI for local SHA-256 fingerprinting and Adena wallet calls.
- Append-only records: previous versions remain available.
- Onyx testnet package path configured for the project's deployment wallet.

## Repository layout

- `gnomod.toml` — Gno module declaration.
- `realm.gno` — stateful BuildProof realm.
- `realm_test.gno` — realm tests.
- `index.html` — browser client.
- `docs/SECURITY.md` — security model and limitations.
- `docs/DEMO.md` — demo walkthrough.

## Develop locally

Install the official Gno toolchain and check out the matching Gno source revision. Set `GNOROOT` to that source tree so the compiler can resolve the Gno standard library.

```sh
gno version
gno fmt -diff .
gno lint .
gno test .
```

To apply formatting after reviewing the proposed changes, run `gno fmt -w .`.

The Gno.land documentation's [Getting started guide](https://docs.gno.land/builders/getting-started/) explains installation and local development.

## Deploy to Onyx testnet

The configured package path is:

```
gno.land/r/g1lmr0mgd750ujcs292m6r0qu2vl9ynru083kl2w/buildproof
```

The configured network is Onyx testnet (`onyx-1`). Deployment still requires a wallet-signed package transaction and sufficient testnet funds. The package is **not considered deployed** until the transaction is confirmed and the realm can be independently queried on the network.

Do not publish a wallet mnemonic or private key. Do not reuse a wallet holding valuable assets for development.

## Verification status

- Gno toolchain: v1.8.1.
- Local realm test command: `gno test .` passed on the matching Gno source checkout.
- CI formatter and linter: pending successful GitHub Actions run.
- Onyx deployment: pending.
- Public hosted frontend and demo recording: pending.

Test results, deployment transaction hash, and a live demo URL will be added only after independent verification.

## License

License selection is pending.
