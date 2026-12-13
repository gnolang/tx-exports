# GnoSec — Deploy Guide (Onyx testnet, `onyx-1`)

> Testnet only. Do NOT deploy to mainnet for the submission.

## 1. Install the toolchain (v1.8.0 — the version other Tavern entries tested against)

```bash
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh -s -- --version v1.8.0
gno version && gnokey version && gnodev --help
```

The prebuilt binaries expect the Gno source tree as `GNOROOT` (they were built
with it baked in as `/__w/gno/gno`, which does not exist here). Fetch the
v1.8.0 source once and point at it (git clone is flaky from this VM; the
release tarball works):

```bash
curl -fsSL -o /tmp/gno-v1.8.0.tar.gz https://codeload.github.com/gnolang/gno/tar.gz/refs/tags/v1.8.0
mkdir -p ~/gno-src && tar xzf /tmp/gno-v1.8.0.tar.gz -C ~/gno-src --strip-components=1
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/gno-src"
```

`gno test` fails with `package std is not in std` / `no such file or directory`
without `GNOROOT` set. The `PATH` + `GNOROOT` exports are also in `~/.bashrc`
so future shells pick them up.

Docs: https://docs.gno.land/builders/getting-started/

## 2. Test locally — MUST be green before any deploy

```bash
cd gnosec
gno test -v .
```

Then boot the local devnet and click through the flow:

```bash
gnodev .
# open http://localhost:8888 -> gno.land/r/dev/gnosec (dev path)
```

Try: post a finding via the Actions tab, acknowledge it, mark it fixed, check the Render page.

## 3. Set the module path to your own address

```bash
# run from the gnosec/ directory, after tests pass
# NOTE: gnomod.toml currently carries a dummy all-q address
# (g1qqqq...qqqq) so that `gno test` runs — the <...> placeholder is not a
# valid module path and `gno test` refuses it. Replace the dummy with your
# real g1 address before deploying.
sed -i 's|gno.land/r/g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq/gnosec|gno.land/r/<your-g1-address>/gnosec|' gnomod.toml
```

The realm path's last element must match the package name (`gnosec`) — do not use a hyphen.

## 4. Create a deploy key and fund it

```bash
gnokey add gnosec-deploy
gnokey list   # copy your g1... address
```

Get test GNOT from the faucet: https://faucet.gno.land (pick Onyx), or https://onyx.testnets.gno.land/faucet.
The deploy key needs roughly 50 GNOT of margin (deploy gas is in the tens of GNOT; the exact fee depends on package size — simulate first, see step 5).

**Mnemonic safety:** the 24-word mnemonic belongs to the user only. Never paste it in chat, never commit it.

## 5. Simulate gas FIRST, then deploy

The fee you offer is deducted in full and never refunded — never copy a flat gas fee from another project.

```bash
RPC=https://rpc.onyx.testnets.gno.land:443

# 1. simulate (gnokey v1.8.0 needs `-simulate only` plus `-gas-wanted`)
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/gnosec" \
  -pkgdir . \
  -simulate only \
  -gas-wanted 100000000 \
  -chainid onyx-1 \
  -remote $RPC \
  gnosec-deploy

# 2. deploy for real (use the gas numbers the simulation reported)
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/gnosec" \
  -pkgdir . \
  -broadcast \
  -gas-wanted <from-simulation> \
  -gas-fee <from-simulation>ugnot \
  -chainid onyx-1 \
  -remote $RPC \
  gnosec-deploy
```

Wait a few seconds for package approval, then browse:
`https://onyx.testnets.gno.land/r/<your-g1-address>/gnosec`

## 6. Known gotchas (from other Tavern entries)

- `gnokey` cannot reach the Onyx RPC from some machines. If commands hang or fail to connect, deploy from a machine where gnokey reaches `https://rpc.onyx.testnets.gno.land:443`.
- `gno test` run directly in the realm directory can complain about missing deps — the prebuilt `gno` binary needs `GNOROOT` pointed at a v1.8.0 source checkout (see step 1). With `GNOROOT=$HOME/gno-src` set, `gno test -v .` runs directly in `gnosec/` — no source-checkout copy needed.
- `gnomod.toml` MUST be real TOML (`module = "..."`, `gno = "0.9"`), not the old `gno.mod` style (`module gno.land/r/...`) — v1.8.0 rejects the old form at parse time. It also validates the module path, so the `<YOUR-G1-ADDRESS>` placeholder cannot be used for testing; the file carries a dummy all-q address until step 3 replaces it with the real one.
- The scaffold was written against the old `std` package (`import "std"`, `std.Address`, `std.GetOrigCaller()`), which v1.8.0 removed. It was migrated with the toolchain's own `gno fix` (stdsplit): `import "chain/runtime/unsafe"`, `Reporter address`, `unsafe.OriginCaller()`. No behaviour change. Note: `gno fix` panics (`nil pointer cannot be marshaled to TOML`) if run while gnomod.toml still holds the `<...>` placeholder — fix the module path first, then run `gno fix`.
- Packages on Gno are immutable: a new version is a new path (e.g. `gnosec2`). Get it right before deploying; a redeploy means a new realm path and a new submission link.
- Do NOT use the old `-simulate` form without `only` on gnokey v1.8.0.

## 7. After deploy

- [ ] Realm page loads on gnoweb, Render shows the board
- [ ] Post one real finding via the Actions tab (use a real realm you audited, e.g. a Tavern entry)
- [ ] Acknowledge it, mark it fixed — prove the lifecycle works on-chain
- [ ] Record the demo video (see VIDEO-PLAN.md)
- [ ] Submit on DoraHacks with repo + README + video + deployment link
