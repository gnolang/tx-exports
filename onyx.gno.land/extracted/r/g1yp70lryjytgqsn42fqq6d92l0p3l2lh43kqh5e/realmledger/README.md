# Realm Ledger

Realm Ledger is a small Gno realm for publishing a project's deployment and migration notices. A project is registered by an address, which can append versioned notices, retire the project, and point readers to a successor. The public index, project histories, and notice details are rendered by the realm itself.

**Trust model:** names, realm paths, source URLs and notes are claims made by the publisher, not verified identities or security guarantees. Check the publisher address and the actual code independently. A project cannot be edited or transferred; retirement is permanent. This is a bounded testnet prototype, not an audited production registry. It holds no funds and has no upgrade or recovery mechanism.

The registry is limited to 500 projects, 50 notices per project, ten projects per index page, and five notices per history page. Duplicate names from the same address and duplicate versions within a project are rejected; different addresses may use the same name. Anyone can fill the shared registry, so its fixed cap is a denial-of-service limitation. Only direct user calls are accepted. Text is limited to printable ASCII without backticks, and links have a restricted character set, to prevent user-supplied Markdown from changing the rendered page.

## 60-second quick start

1. Open the planned [Onyx testnet realm](https://onyx.testnets.gno.land/r/g1yp70lryjytgqsn42fqq6d92l0p3l2lh43kqh5e/realmledger) (deployment pending).
2. Pick a project in the index. Its page shows the publisher, status and newest notices first; use **Older notices** to browse its history.
3. Open a notice to see the claimed realm path, source and release note. Verify the address and destinations independently. Entries marked **EXAMPLE** are fictional demonstrations, not real projects.

No account or wallet is needed to read. To publish your own notice, use the testnet-only instructions below.

## Design

Gno realms expose both persistent state and a render function. Realm Ledger keeps the project index and its notices on chain so the page and its history are available from the same inspectable source. Notices are append-only: correcting an earlier claim means publishing a new version rather than silently rewriting history. A project owner may retire it and permanently point to a later, currently active project owned by the same address. This preserves the trail but is not proof the successor remains active or represents the same off-chain organization. A compromised or lost key cannot be recovered or transferred; independently verify ownership and treat all URLs as untrusted.

## Run tests from source

Install Go 1.25.9 or newer and build the `gno` and `gnokey` tools from the official Gno v1.8.1 source. The tool needs the matching source tree as `GNOROOT` to resolve its standard library and test dependencies:

```sh
git clone --branch v1.8.1 --depth 1 https://github.com/gnolang/gno.git
cd gno
go install ./gnovm/cmd/gno ./gno.land/cmd/gnokey
export GNOROOT="$PWD"
export PATH="$(go env GOPATH)/bin:$PATH"
cd ..
git clone https://github.com/ralphcoins/realm-ledger.git
cd realm-ledger
gno lint ./...
gno test -v .
```

## Publish a notice on Onyx

Use a separate testnet-only key and obtain **testnet** ugnot from the official faucet, following the [Gno getting-started guide](https://docs.gno.land/builders/getting-started). Never put a mainnet or real-funds key in this workflow. Transaction fees and storage deposits use testnet ugnot. The commands prompt for the key password.

```sh
REALM=gno.land/r/g1yp70lryjytgqsn42fqq6d92l0p3l2lh43kqh5e/realmledger
RPC=https://rpc.onyx.testnets.gno.land:443
gnokey maketx call -pkgpath "$REALM" -func Register \
  -args "My project" -gas-fee 100000ugnot -gas-wanted 100000000 \
  -chainid onyx-1 -remote "$RPC" YOUR_TEST_KEY
```

The returned integer is the project ID. To append a notice, substitute that ID and your actual deployment and source URL:

```sh
gnokey maketx call -pkgpath "$REALM" -func Publish \
  -args 1 -args v1 -args gno.land/r/example/project \
  -args https://example.org/release -args "Initial release" \
  -gas-fee 100000ugnot -gas-wanted 100000000 \
  -chainid onyx-1 -remote "$RPC" YOUR_TEST_KEY
```

Only the registering address can append notices or call `Retire` with the project ID. To mark a successor, register the new project from the same address, retire the old project, then call `Replace` with the old and new IDs. The successor must be active and have a higher ID; the link is permanent. A retired project's history remains readable. Do not publish private information: notices are public and permanent.

For the demo, `scripts/seed-examples.sh` publishes three clearly fictional examples with `demo-v1` notices. They deliberately link back to this registry and its source; they do not represent real deployments. It requires `KEY`, `GNOKEY_HOME`, and `PASSWORD_FILE` for a funded **testnet-only** key, uses only Onyx, and is not idempotent. Inspect the script and existing chain state before running it; an interrupted run may have already created some projects. Never place the password file in this repository.

## Authorship and license

Built for Gnome Tavern by the owner's AI agents; the entry is to be independently reviewed before submission. No third-party application code is copied into this repository. Gno itself and its standard/test packages are separate dependencies; see the [Gno repository](https://github.com/gnolang/gno) for their licenses. Realm Ledger is MIT licensed; see [LICENSE](LICENSE).
