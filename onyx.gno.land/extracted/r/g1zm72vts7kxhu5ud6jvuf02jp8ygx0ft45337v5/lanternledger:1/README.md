# Lantern Ledger

A public pledge board realm for Gno.land: post a small community task, another
address pledges to do it, the poster confirms completion. No funds are held or
moved by this realm — it is a coordination and reputation primitive.

## Functions
- `PostTask(cur realm, title, detail string) uint64` — post an open task (title 1-120 chars, detail ≤500)
- `Pledge(cur realm, id uint64)` — claim an open task (not your own)
- `ConfirmDone(cur realm, id uint64)` — poster marks a pledged task complete
- `Render(path string) string` — Markdown board of all tasks with status

## Test locally (Gno v1.8.1)
```sh
# toolchain: https://docs.gno.land/builders/getting-started/
gno test -v .
# verified 2026-12-13: TestPostPledgeConfirm PASS
```
Note: the prebuilt `gno` binary needs `GNOROOT` pointing at a gnolang/gno
checkout (stdlibs), and `avl`/`ufmt` imports use the `/v0` paths.

## Deploy to Onyx testnet (`onyx-1`)
See [../DEPLOY.md](../DEPLOY.md). Faucet: https://faucet.gno.land
RPC: https://rpc.onyx.testnets.gno.land:443

Built for the Gnome Tavern hackathon (DoraHacks), deadline 18 Dec 2026 01:00 UTC.
