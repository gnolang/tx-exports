# Deploying governance/v1

This is the deployment procedure for the governance library. It is a
separate, deliberate step: a `/p/` package is immutable after
publication, so do not run this until the code has been reviewed and
the deployer has given an explicit go-ahead.

## Exact package path

```
gno.land/p/nym-sheik001/governance/v1
```

Package name: `governance`. Version: `v1`. Directory in this repo:
`p/governance/v1/`.

## Pre-deployment verification (already done, 2026-12-04)

- **Namespace:** the deployer key (`deployer`,
  `g1yy8rdwhmmqjh7jk4dgqjp62k39h64xjjtf2e2m`) is authorized for
  `nym-sheik001` on Onyx testnet. Confirmed on-chain:
  `r/sys/names.IsAuthorizedAddressForNamespace(deployer, "nym-sheik001")`
  returns `true`, and the same call for an unrelated address returns
  `false`. The deployer also proved this empirically by deploying
  `guild3` under the same namespace (tx
  `HRK45jR1QzgAndKscCH32PFanB8cCnqECopHTAO97YE=`, block 1613035).
- **Path free:** `gno.land/p/nym-sheik001/governance/v1` returns
  "package not found" on Onyx — nothing is deployed there yet.
- **Toolchain:** Gno v1.8.1, Go 1.25.9, language version `0.9`.
- **Tests:** 16 library tests pass, 0 fail (`gno test ./p/governance/v1`).
  5 example-realm tests pass, 0 fail. All 31 guild3 tests pass
  unchanged. `gno lint` is clean on the library and the example.
- **Dry-run simulation (2026-12-04):** `gnokey maketx addpkg` with
  `-simulate only` succeeded. Gas used 20,717,261; suggested
  gas-wanted with 5% margin 21,753,125; gas fee 21,753 ugnot. The
  simulation passing means the namespace authorization check, the
  package compilation, and the gas estimation all succeeded on-chain.
- **Deployer balance:** 2,742,643 ugnot (2.74 GNOT) — far above the
  ~22,000 ugnot gas fee. The storage deposit for a ~4.5 KB package is
  small relative to this balance.

## Deployment command

Run from the repository root. The deployer key password is read from
`~/.gnokey-pass` (mode 600); it is never printed or committed.

```bash
cd ~/work/gno-guild
(cat ~/.gnokey-pass; head -1 ~/.gnokey-pass) | \
  gnokey maketx addpkg \
    -pkgdir ./p/governance/v1 \
    -pkgpath gno.land/p/nym-sheik001/governance/v1 \
    -gas-fee 1000000ugnot \
    -gas-wanted 30000000 \
    -broadcast \
    -chainid onyx-1 \
    -remote https://rpc.onyx.testnets.gno.land:443 \
    -insecure-password-stdin \
    deployer
```

Notes:

- `gnokey` and `gno` need `GNOROOT=/home/hatch/.gno/src` exported.
  On this machine, outbound RPC traffic goes through the egress proxy;
  use `~/work/gno-run-onyx.sh` as the wrapper (it bind-mounts the
  hosts file that maps the RPC host to the local tunnel). See
  `~/TOOLS.md` and the Stage A notes for the tunnel setup.
- `deploy.sh` in this repo is a generic wrapper, but it prompts for a
  password with no TTY, so it fails in this environment. The command
  above (password via stdin) is the working form. Do not use
  `deploy.sh` as shipped for this package.
- `-gas-wanted 30000000` is above the simulated 20,717,261 gas used,
  with comfortable margin. `-gas-fee 1000000ugnot` is the fee cap;
  the actual fee is ~22,000 ugnot at the current gas price.
- Do **not** add a `replace` directive to the library's `gnomod.toml`.
  A module carrying `replace` cannot be deployed (`addpkg` refuses
  it). The library has no `replace` directive; only the example
  realm resolves it locally via the workspace `gnowork.toml`.

## After deployment

1. Record the transaction hash and block height in this file and in
   the repository README.
2. Verify the package resolves on-chain:
   `gnokey query "vm/qrender" --data "gno.land/p/nym-sheik001/governance/v1:"`
   should return the package's Render output (or at least not
   "package not found").
3. Update the Governance Library page (`web/app.js`, `vGovernance`)
   and the package README to say "Deployed" with the transaction
   hash, and update the status pill from "Pending deployment" to
   "Deployed".
4. Update `p/governance/v1/INTEGRATION.md` to record the publication
   and the Guild integration as the next step (it is a separate
   decision: it requires deploying a new realm version, not an
   in-place upgrade).
5. Do not edit the library source after publication. Any change goes
   in a new versioned path (`.../governance/v2`).

## Risks

- **Immutability:** the code at this path can never be changed after
  publication. A bug found later means publishing `v2` and asking
  consumers to re-point their imports. This is why the review step
  matters more than the deployment step.
- **Namespace scope:** the path is under Daud's `nym-sheik001`
  namespace. Anyone can read and import it, but only the deployer
  can publish under that namespace. If the deployer key is lost, no
  further versions can be published under `nym-sheik001`.
- **Gas:** the simulated gas (20.7M) is an estimate. If the actual
  deployment uses more, the transaction fails and nothing is
  published (the fee is still spent). The 30M gas-wanted gives
  ~45% headroom over the simulation.
- **Testnet only:** this is Onyx testnet. Mainnet deployment would
  need a separate review, a mainnet deployer key, and real GNOT.
