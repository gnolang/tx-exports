# NFT Marketplace Implementation Plan

## Goal

Replace the current minisocial example with a Gno NFT minting and fixed-price marketplace, plus a lightweight web client that connects to Adena. Target the current Gno Onyx testnet first.

## On-chain realm

- Replace post storage and operations with NFTs containing an ID, name, description, image URI, metadata URI, original minter, current owner, and optional listing price.
- Require a fixed 1 GNOT mint payment in addition to the transaction's network gas; pay the deployment admin.
- Support owner-authorized NFT transfers, fixed-price listings, listing cancellation, and purchases that verify exact GNOT payment and transfer payment and ownership atomically.
- Expose read-only NFT and marketplace data, and render a human-readable realm page.
- Retain original-minter identity, but defer marketplace commissions and royalty payments.

## Web client

- Replace the old app with a standalone browser client, using Adena's documented injected provider to connect, read account/network details, and request signed realm calls.
- Read realm state from Gno's structured `vm/qeval_json` query endpoint.
- Support minting, transfers, fixed-price listings, cancellations, and purchases. Collect metadata and image URIs from users; no upload/pinning provider or credentials exist in this workspace.
- Default to Onyx testnet (`onyx-1`, `https://rpc.latest.testnets.gno.land:443`) and show the selected network and transaction details.

## Validation and rollout

- Add focused realm tests for authorization, input validation, payment verification, ownership transitions, and failed transactions.
- Run the web client's JavaScript checks and Gno formatting/tests where the local toolchain supports them.
- Deploy and verify on testnet after choosing a deployment package path; do not deploy without wallet approval.

## Current constraint

The existing `gno test .` baseline fails on Windows while resolving `gno.land/p/nt/...` dependencies, reporting backslash-separated package paths. Recheck after changes and report separately from any code issues.


## Actual Marketplace implementation

### On-chain realm (`posts.gno`, `types.gno`, `render.gno`)

#### Data model (`types.gno`)
Replace the flat `NFT` struct with collection-aware fields and add a `Collection` type:
- Add `CollectionID`, `RoyaltyBPS`, `Approved`, `ApprovedForAll` to `NFT`
- Add `Collection` struct (`ID`, `Name`, `Symbol`, `Creator`, `Supply`)
- Change global `nfts` from `[]*NFT` slice to `map[int]*NFT` for O(1) lookups
- Add `collections map[string]*Collection`

#### Fix `BuyNFT` payment flow (critical)
Current bug: `BuyNFT` sends `ListingPrice` from the **realm's own balance** to the seller, ignoring the buyer's attached payment entirely.
- Change `requirePayment(price)` to verify the buyer attached exactly the listing price
- Compute splits: platform fee, royalty (GRC-2981 style), seller payout
- Mutate state (owner transfer, unlist) **before** sending coins (reentrancy safety)
- Send funds directly: seller receives `price - fee - royalty`, creator receives royalty, platform receives fee
- Add refund policy for overpayment (exact payment required for MVP, refund excess later)

#### Events
Add `chain.Emit` calls to every mutation:
- `Minted`, `Transferred`, `Listed`, `ListingClosed`, `Sold`
Without events, nothing off-chain can reliably track state.

#### Read getters
Implement getters the frontend already calls but that do not exist on-chain:
- `GetNFT(id)`, `OwnerOf(id)`, `GetCreator(id)`, `GetRoyaltyBPS(id)`
- `GetListingsPage(offset, limit)` — pipe-delimited text
- `GetCollectionsJSON()`, `IsPaused()`, `GetFee()`, `EstimateFee(price)`

#### Admin controls
- `SetPaused(bool)`, `SetFee(mode, value)` (fee percent capped at 5000 bps)
- `Withdraw(amount)` — admin withdraws realm balance
- `requireAdmin(cur)` helper checking deployer address

#### Minting
- `MintNFT` accepts `collectionID` and sets `RoyaltyBPS`
- Keep fixed 1 GNOT mint payment to admin

### Separate marketplace realm (`market.gno`)

Create a second, collection-agnostic realm per `prod_plan.md` Phase 3:
- Never holds tokens; relies on approvals from the collection realm
- Adapter interface (runtime realm calls): `OwnerOf`, `IsApprovedOrOwner`, `TransferFrom`
- Functions: `RegisterCollection`, `List`, `Cancel`, `Buy`, `MakeOffer`/`TakeOffer`/`CancelOffer`, `SetFee`, `GetListingsPage`
- Deployment order: collection realm first, then market realm, register collections, update `web/config.js` with both paths

### Frontend (`web/`)

- Remove demo data pollution: stop concatenating `DEMO_NFTS`/`DEMO_LISTINGS` with real on-chain data
- Implement separate-realm transaction flow: `Approve` + `List` (collection + market), `Buy` (market), `Cancel` (market)
- Fix transaction status honesty: do not mark `success()` before chain confirmation
- Implement missing read getters in `market.ts` wrappers
- Fix `Activity.tsx`: separate sales (from `Sold` events), listings, and offers
- Fix `Create.tsx` token ID discovery: use `Minted` event ID instead of polling by name+URI
- Fix file upload: remove Pinata POST with no API key, or integrate real pinning with credentials
- Rename `package.json` from `minisocial-frontend`

### Tests (`posts_test.gno`)

Add tests for:
- `MintNFT` correct/wrong payment, admin receives funds
- `BuyNFT` exact payment, overpayment panic, buyer==owner panic, non-listed panic
- `ListNFT` price<=0 panic, already listed panic, non-owner panic
- `CancelListing` non-owner panic, not listed panic
- `TransferNFT` listed NFT panic, non-owner panic, invalid recipient panic
- `SetPaused`/`SetFee`/`Withdraw` access control
- Royalty and fee split on buy

### Phased rollout

| Phase | Action |
|-------|--------|
| **1** | Harden `posts.gno`: events, fix `BuyNFT` payment source, add read getters, add admin controls (`SetPaused`, `SetFee`, `Withdraw`). No breaking changes. |
| **2** | Add `CollectionID`, `RoyaltyBPS`, `Approved`, `ApprovedForAll`. Add `CreateCollection`, `Approve`, `SetApprovalForAll`, `TransferFrom`. Keep single-realm structure. |
| **3** | Deploy separate `market.gno`. Route List/Cancel/Buy through market realm. Update frontend to call both realms. |
| **4** | Deploy indexer listening to `chain.Emit` events. Switch frontend reads to indexer API; keep writes via RPC/Adena. |
| **5** | Security audit, testnet staging on `onyx-1`, then mainnet `gnoland-1`. |

### Immediate next steps

1. Fix `BuyNFT` so payment comes from the buyer's attached coins, not the realm balance.
2. Add `chain.Emit` events to all five mutation functions.
3. Implement read getters (`GetNFT`, `OwnerOf`, `GetListingsPage`, `GetCollectionsJSON`, `IsPaused`, `GetFee`).
4. Remove demo data from `Explore` and `Activity`.
5. Deploy separate market realm only after collection realm is hardened.



## Market design implemntation
Now point where it previously used  gno.land/r/g1t2mur5wq232ynst7tn2dfvq3qvppp3s0rkk6xm/nftmarketplace to  gno.land/r/g1t2mur5wq232ynst7tn2dfvq3qvppp3s0rkk6xm/nftmarketplace_01  our newly deployed realm with the updted contracts