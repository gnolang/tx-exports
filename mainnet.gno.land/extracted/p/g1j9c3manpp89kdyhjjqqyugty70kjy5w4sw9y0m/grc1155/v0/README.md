# grc1155: a GRC1155-compatible multi-token package for Gno.land

`gno.land/p/g1j9c3manpp89kdyhjjqqyugty70kjy5w4sw9y0m/grc1155/v0` is a
multi-token (ERC1155-style) token package for Gno.land realms. One `Token`
issues many `TokenID`s, each with its own balance, total supply, and optional
URI override, and movements go through capability `Teller`s rather than raw
caller identity. This is the same security model as `gno.land/p/nt/grc721/v0`,
extended to batches.

## Comparison with the quarantined `p/nt/grc1155`

`examples/quarantined/gno.land/p/nt/grc1155/v0` (issue
[gnolang/gno#6202](https://github.com/gnolang/gno/issues/6202)) has five
documented gaps. This package resolves four directly and intentionally omits
the stubbed `Safe*` receiver-acceptance methods rather than faking them, so
it is **not** drop-in interface-compatible with the quarantined `IGRC1155`.

### Gap-by-gap summary

| # | Quarantined gap | Status here |
|---|---|---|
| 1 | Events were constructed then dropped | **Resolved.** Every state change emits via `chain.Emit`: `NewToken`, `TransferSingle`, `TransferBatch`, `ApprovalForAll`, `URI`. |
| 2 | "Safe" receiver checks were `return true` stubs | **Deliberately omitted.** `SafeTransferFrom`/`SafeBatchTransferFrom` are removed rather than stubbed; receiver acceptance needs a contract registry, and keeping a `Safe*` name without one implies false safety. |
| 3 | Authorised with `unsafe.OriginCaller()`, so any realm a user called could move their tokens | **Resolved.** Writes resolve the actor per frame (`cur.Previous()` via `CallerTeller`) with `IsCurrent()` checks, and `guardHome` confines frame-relative tellers to the token's own realm (`ErrForeignCallerTeller` abroad). |
| 4 | Impl type unexported, could not be extended | **Resolved.** `Token` is exported with unexported fields; realms compose through `Teller`, `PrivateLedger`, and the `Extension` hook interface. |
| 5 | One global URI, no per-token supply or enumeration | **Resolved.** Per-token `TotalSupply(tid)`, `Exists(tid)`, `URI(tid)` (per-id override over a `{id}` template), cursor pagination (`HoldingsAfter`), offset pagination (`HoldingsOf`, `TokenIDs`). |

### Method-by-method comparison against quarantined `IGRC1155`

| Quarantined `IGRC1155` | `grc1155/v0` (`*Token` / `Teller`) | Compatibility note |
|---|---|---|
| `SafeTransferFrom(from, to, tid, amount)` | `Teller.TransferFrom(_ int, rlm realm, from, to, tid, amount)` | Breaking by design: drops unimplemented `Safe` prefix and takes caller's `rlm` for frame-based auth. |
| `SafeBatchTransferFrom(from, to, batch, amounts)` | `Teller.BatchTransferFrom(_ int, rlm realm, from, to, tids, amounts)` | Breaking by design: same as above; all-or-nothing validation (including duplicate IDs and overflow). |
| `SetApprovalForAll(operator, approved)` | `Teller.SetApprovalForAll(_ int, rlm realm, operator, approved)` | Takes caller's `rlm` instead of reading `unsafe.OriginCaller()`. |
| `BalanceOf(owner, tid) (int64, error)` | `Token.BalanceOf(owner, tid) (int64, error)` | Same signature. |
| `BalanceOfBatch(owners, batch) ([]int64, error)` | `Token.BalanceOfBatch(owners, tids) ([]int64, error)` | Same signature. |
| `IsApprovedForAll(owner, operator) bool` | `Token.IsApprovedForAll(owner, operator) bool` | Same signature. |
| *(none)* | `TotalSupply`, `Exists`, `URI`, `HoldingsAfter`, `HoldingsOf`, `TokenIDs`, `RenderHome` | Added read/metadata/enumeration surface. |
| *(none)* | `PrivateLedger` (`Mint`, `MintBatch`, `Burn`, `BurnBatch`, `SetURI`, `SetDefaultURI`, `RegisterExtension`) | Issuer-only writes separated from public `*Token`. |
| *(none)* | `CallerTeller`, `ReadonlyTeller`, `RealmTeller`, `RealmSubTeller`, `ImpersonateTeller`, `IsCanonicalTeller` | Capability tellers ported from `p/nt/grc721/v0`. |

## Direct answers to `gnolang/gno#6202`

Issue [#6202](https://github.com/gnolang/gno/issues/6202) asked builders five
concrete adoption questions. Based on building and running Tavern Forge:

1. **Multi-token implementation today:** We built `grc1155/v0` under our own
   namespace rather than forking the quarantined package, because the auth and
   event gaps required replacing the core write path.
2. **Does `igrc1155.gno` cover game/inventory use cases?** The read methods
   do; the write methods do not (no `realm` parameter for Teller auth), and
   any gnoweb-rendered realm needs per-token `TotalSupply`, per-token `URI`,
   and cursor enumeration (`HoldingsAfter`), which `IGRC1155` lacks.
3. **Which gaps actually blocked Forge?** Gaps **1** (no `chain.Emit` events
   for indexers), **3** (`unsafe.OriginCaller()` confused-deputy risk), and
   **5** (no supply/metadata/enumeration for inventory and catalog rendering)
   were hard blockers. Gap **4** (unexported struct) blocks external
   composability. Gap **2** (receiver acceptance) did not block Forge and is
   better omitted until Gno has a receiver registry.
4. **Shared `p/nt/grc1155` vs. own namespace?** We would adopt a canonical
   `p/nt/grc1155` once available: wallets, indexers, and marketplaces benefit
   far more from one shared event schema and Teller interface than each team
   owning a slightly different package. User-namespace deployment is a pragmatic
   bridge while `p/nt` requires a governance/hardfork slot.
5. **Existing interface soon vs. redesigned standard later?** **Redesigned
   later**, specifically one adopting the `p/nt/grc721/v0` Teller model, real
   `chain.Emit` events, and metadata/enumeration from day one. Graduating the
   quarantined `unsafe.OriginCaller()` interface just to land sooner would lock
   an insecure auth model into a canonical path.

## Usage in a realm

See [`examples/tavern-tickets/`](../../examples/tavern-tickets/) for a complete
copy-paste starter realm (issuer mint, holder burn, self and delegated
transfers, cursor-paginated `Render`). Minimal shape:

```go
package mygame

import (
	"gno.land/p/g1j9c3manpp89kdyhjjqqyugty70kjy5w4sw9y0m/grc1155/v0"
)

var (
	token      *grc1155.Token
	ledger     *grc1155.PrivateLedger
	userTeller grc1155.Teller
)

func init(cur realm) {
	token, ledger = grc1155.NewToken("My Game Items", "ITEM",
		"/r/<your-namespace>/mygame/v0:item/{id}", 0, cur)
	userTeller = ledger.CallerTeller()
}

// Export *Token for reads and foreign RealmTellers; never export PrivateLedger.
func Token() *grc1155.Token { return token }

// Crossing wrappers hand the frame's cur to the teller; the teller resolves
// the acting account as cur.Previous() and is home-guarded.
func Transfer(cur realm, to address, tid grc1155.TokenID, amount int64) error {
	return userTeller.TransferFrom(0, cur, cur.Previous().Address(), to, tid, amount)
}

func TransferFrom(cur realm, from, to address, tid grc1155.TokenID, amount int64) error {
	return userTeller.TransferFrom(0, cur, from, to, tid, amount)
}

func SetApprovalForAll(cur realm, operator address, approved bool) error {
	return userTeller.SetApprovalForAll(0, cur, operator, approved)
}
```

Issuer-side operations (`Mint`, `MintBatch`, `Burn`, `BurnBatch`,
`SetURI`, `SetDefaultURI`, `RegisterExtension`) live on `*PrivateLedger`,
which only the creating realm ever holds. Holder-side operations go through
a `Teller`: `CallerTeller` (per-caller, home-guarded), `ReadonlyTeller`
(reads only), `RealmTeller`/`RealmSubTeller` (bound to the calling realm's
own address), and `ImpersonateTeller` (admin-grade, ledger-holder only).

## Enumerating holdings (prefer `HoldingsAfter`)

`HoldingsOf(owner, offset, limit)` restarts at the owner's first AVL key and
skips `offset` entries on each call, so walking a large inventory with fixed
offset pages costs `O(n^2)` overall. Use `HoldingsAfter(owner, after, limit)`
instead. It seeks directly past `owner:after` in `O(log n + page)` time:

```go
var allIDs []grc1155.TokenID
var allBals []int64

after := grc1155.TokenID("")
for {
	ids, bals := token.HoldingsAfter(owner, after, 50)
	if len(ids) == 0 {
		break
	}
	allIDs = append(allIDs, ids...)
	allBals = append(allBals, bals...)
	if len(ids) < 50 {
		break
	}
	after = ids[len(ids)-1]
}
```

## Identity, input guards, and regression tests

- `Token.ID()` is `pkgPath + "." + symbol` with no per-creation
  discriminator, so a realm must not create two tokens with the same symbol,
  or their IDs collide in indexers and registries.
- **Lowercase Bech32 only:** write paths enforce `addr.IsValid()` and
  canonical lowercase spelling so tokens can never be stranded under an
  uppercase spelling that differs from frame-derived identities.
- **Safe `URI(tid)`:** `URI(tid)` substitutes `{id}` on-chain with the raw
  `TokenID` string (unlike EIP-1155's client-side 64-hex substitution). IDs
  outside the write-path charset (`[A-Za-z0-9_.-]`) make `URI` return `""`
  rather than reflecting unvalidated text into markdown.

Deployed regression tests covering these three invariants in
[`token_test.gno`](./token_test.gno)
([source](/p/g1j9c3manpp89kdyhjjqqyugty70kjy5w4sw9y0m/grc1155/v0$source&file=token_test.gno)):

- `TestHoldingsAfter`: cursor paging, invalid cursor rejection, page-size clamping
- `TestUppercaseAddressRejected`: uppercase Bech32 rejected across mint, burn, transfer, batch, and approval
- `TestURIRejectsUnvalidatedID`: invalid/markdown-bearing IDs yield `""`

## Events

Every state change emits via `chain.Emit`. `TransferSingle`/`TransferBatch`
carry EIP-1155 attributes: `token`, `operator`, `from`, `to`, `id`/`ids`,
`value`/`values` (batch ids and values comma-joined). `operator` is the
spender for `TransferFrom`/`BatchTransferFrom` and empty for mint/burn,
which have no spender. `Mint`/`MintBatch` emit with empty `from`,
`Burn`/`BurnBatch` with empty `to`. `ApprovalForAll` uses `owner`/`to`/
`approved`; `URI` carries `id` for per-token overrides and omits it for
the default template. A batch that returns an error emits nothing.

## Deliberate omissions

- **No `Safe*` functions.** EIP-1155's receiver-acceptance check
  (`onERC1155Received`) needs a registry of receiver contracts; providing a
  "safe" alias without one would imply safety that does not exist.
- **No per-token approvals.** EIP-1155 has none either; operator approval
  (`SetApprovalForAll`) covers all token ids.

## Import footprint

Deployed imports: `gno.land/p/nt/avl/v0` plus stdlibs (`chain`,
`math/overflow`, `strconv`, `strings`, `errors`). No `ufmt`, no `seqid`, no
other `/p/` or `/r/` packages. The transitive closure stays minimal, so
chain-level package approval stays cheap.
