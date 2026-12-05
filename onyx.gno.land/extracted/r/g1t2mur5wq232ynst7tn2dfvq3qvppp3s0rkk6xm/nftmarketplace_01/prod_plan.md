# Production-Grade NFT Platform Plan

This document details how to evolve `gno.land/r/hack/minisocial` from a single-slice NFT realm into a production-grade NFT platform on Gno.land. It covers the on-chain realm, storage, off-chain infrastructure, frontend, security, and a phased migration path.

---

## 1. Current state (reference)

### On-chain (types.gno, posts.gno)
- Single global `[]*NFT` slice holding all NFTs.
- `MintNFT` accepts exactly 1 GNOT (`mintPrice = 1000000 ugnot`) and pays the deployer `admin`.
- `TransferNFT`, `ListNFT`, `CancelListing`, `BuyNFT` — owner-authorized, exact payment required.
- `GetNFTsJSON()` returns a JSON array; `Render()` emits markdown.
- `init` sets `admin = cur.Previous().Address()`.

### Web client (web/)
- Adena provider connection, `vm/qeval_json` queries via RPC, mint/list/cancel/transfer/buy transactions, IPFS `https://ipfs.io/` gateway fallback.

### Constraint
- `gno test .` baseline fails on Windows resolving `gno.land/p/nt/...` backslash paths (environment issue, tracked in plan.md:28).

---

## 2. Guiding production principles

1. **Separate token ledger from marketplace logic.** Token ownership/approval/metadata lives in a GRC-721-compatible collection; the marketplace is a distinct, non-custodial realm.
2. **Non-custodial by default.** Listings never move tokens into the marketplace realm. Seller approves the marketplace address; token moves seller→buyer only at fill time.
3. **Payments are verified exactly.** Refund overpayment where supported; never trust caller-supplied amounts without re-verification at execution.
4. **Royalties are first-class.** GRC-2981 royalty payouts to creators on secondary sale, enforced at the marketplace level.
5. **Events as history.** Emit `chain.Emit` events for every state change; closed listings are deleted to reclaim storage deposit, but events persist for indexing.
6. **No mutable on-chain admin privileges beyond necessity.** Fee/royalty config is admin-set but capped; emergency pause is explicit and versioned.
7. **Off-chain index for reads.** Direct `vm/qeval_json` queries are acceptable for MVP; production needs an indexer + DB + API for search, filters, and activity feeds.

---

## 3. On-chain implementation

### 3.1 GRC-721 collection realm (`types.gno` → collection)

Split the current `NFT` struct into a collection-aware token ledger:

```go
type NFT struct {
    ID           int
    CollectionID string
    Name         string
    Description  string
    ImageURI     string
    MetadataURI  string
    Creator      address
    Owner        address
    Approved     address        // single-token approval (ERC-721 style)
    ApprovedForAll map[address]bool // operator approval
    Listed       bool
    ListingPrice int64
    RoyaltyBPS   int64          // creator royalty, basis points (e.g. 250 = 2.5%)
}
```

Add `GRC-721` primitives:
- `Mint(collectionID, ...)` — only the collection issuer/whitelisted minter may mint; records `Creator`.
- `TransferFrom(cur, from, to, collectionID, tokenID)` — verifies caller is owner, approved, or operator; checks `ApprovedForAll`; emits `Transfer`.
- `Approve(cur, to, collectionID, tokenID)` / `SetApprovalForAll(cur, operator, approved)`.
- `OwnerOf(collectionID, tokenID)` / `BalanceOf(owner)` / `TokenURI(tokenID)`.
- Collection registry: `CreateCollection(cur, name, symbol, creator)` returning a `CollectionID`.

Keep input validation from `validNFTInput` (name ≤80, description ≤500, URIs ≤2048, https:// or ipfs:// only, no control chars).

### 3.2 Marketplace realm (new file `market.gno`)

A generic, collection-agnostic marketplace. It should not import a specific collection package; instead collections register a `market.NFT` adapter at runtime (mirroring gnomarket/nftmarketv2):

```go
type NFTAdapter interface {
    OwnerOf(collectionID string, tokenID int) address
    IsApprovedOrOwner(cur realm, caller address, collectionID string, tokenID int) bool
    TransferFrom(cur realm, from, to address, collectionID string, tokenID int)
}
```

Core functions:
- `RegisterCollection(cur, collectionID string, adapter ...)` — admin/owner registers a compliant collection once.
- `List(cur, collectionID string, tokenID int, price int64, expiresAt int64)` — caller must own token and have approved marketplace address; records listing intent only (no escrow); replaces any existing listing for that token; emits `Listed`.
- `Cancel(cur, collectionID string, tokenID int)` — only seller may cancel; also allow anyone to clear expired/listings where seller no longer owns the token (storage-deposit cleanup); emits `ListingClosed`.
- `Buy(cur, collectionID string, tokenID int, price int64)` — buyer sends exact price; realm re-verifies ownership/approval are still valid (custody epoch check); moves token directly seller→buyer; splits payment: seller gets `price - fee - royalty`, creator gets royalty (GRC-2981), platform gets fee; emits `Sold`.
- `MakeOffer` / `TakeOffer` / `CancelOffer` — optional second phase; funds escrowed in realm until taken or expired.
- `SetFee(cur, mode, value)` — admin-only; mode "flat" (ugnot) or "percent" (basis points); cap percent at 5000 (50%), flat clamped to sale price.
- `GetFee()`, `EstimateFee(price)` — read helpers for frontend display.
- `GetListingsPage(offset, limit)` — pipe-delimited text page for frontend parsing.

Payment handling:
- `Buy` accepts `ugnot` only (matching the chain's non-restricted denomination). Refund any sent amount above exact price.
- `sendRealmCoins` replaced by direct `banker` send with exact amounts; never hold funds across transactions.

### 3.3 Events

Emit for every mutation:
- `Minted(collection, token, creator, owner)`
- `Transferred(collection, token, from, to)`
- `Listed(listing, collection, token, seller, price, currency, fee_bps, expires_at)`
- `ListingClosed(listing, status)` — status: filled/cancelled/expired/replaced
- `Sold(listing, collection, token, buyer, seller, price, currency, fee_bps, royalty_bps)`
- `OfferMade/Taken/Cancelled` (phase 2)

---

## 4. Storage & metadata

### 4.1 On-chain metadata standard
Use OpenSea-compatible JSON:
```json
{
  "name": "...",
  "description": "...",
  "image": "ipfs://<CID>/... or https://...",
  "external_url": "...",
  "attributes": [{"trait_type": "...", "value": "..."}],
  "royaltyBPS": 250
}
```
Store only the `metadataURI` on-chain; media lives off-chain.

### 4.2 Durable storage
- Pin metadata + media to IPFS via a pinning service (Pinata / nft.storage / web3.storage) or Arweave for permanence.
- Client resolves `ipfs://` through a gateway with fallback (already done in `web/app.js` `resolveImageURI`); add multiple gateways and cache headers.
- Lazy minting (phase 2): creator signs an EIP-712-style mint voucher off-chain; marketplace mints at purchase so creators pay no upfront gas until sold.

---

## 5. Off-chain infrastructure

### 5.1 Indexer
- Listen to `chain.Emit` events via RPC polling or a Gno event stream.
- Store normalized events in Postgres: `collections`, `tokens`, `listings`, `offers`, `sales`, `transfers`.
- Replay from genesis on startup; handle reorgs if applicable.

### 5.2 Backend API
- GraphQL or REST aggregator over the indexed DB.
- Endpoints: collection search, token detail (with traits/rarity), listings filter/sort, user profile (owned, listed, activity), sale history.
- Admin tools: collection verification, content moderation flags, fee configuration, emergency pause.

### 5.3 Caching & delivery
- CDN (Cloudflare) for static assets and media gateways.
- Redis for hot query caching and rate limiting.

---

## 6. Frontend (`web/`) enhancements

- Keep Adena provider integration; add network/chainId validation before every transaction (already present).
- Replace direct `vm/qeval_json` reads with the backend API where available; fall back to RPC queries for real-time state.
- Rich NFT cards: traits/rarity, royalty info, listing badge, buyer/seller history.
- Filters: collection, price range, listed/unlisted, traits, verified collections.
- Modals/forms: list (price + expiry), offer, buy (price breakdown: seller, royalty, platform fee), transfer.
- Lazy-mint UI: creator uploads metadata/media to a pinning service (off-chain step), signs voucher.
- Wallet UX: connect/disconnect, address truncation, transaction status polling, error toasts.
- Bot protection for drops: signed mint vouchers via backend, rate limiting per address/IP.

---

## 7. Security & compliance

- Reentrancy: effects before interactions (update state before sending coins); use `banker` sends only after ownership transfer.
- Input validation: price > 0, expiry within 90 days, URIs scheme-restricted, no control characters.
- Replay protection for off-chain orders: include `chainId`, `contract`, `nonce`, `expiry` in signed payloads.
- Fee caps: platform fee percent ≤ 5000 bps; royalty ≤ 1000 bps (10%).
- Role separation: minter role vs admin role vs pause role; no single deployer-owned god key.
- Pausable / circuit breaker: `SetPaused` stops new listings; Buy/Cancel keep working (no stuck tokens).
- External audit + bug bounty before mainnet; fuzz/property tests on realm functions.
- KYC/AML and content moderation if enabling fiat on-ramps or user-generated media; jurisdictional legal review.

---

## 8. Phased migration plan

### Phase 1 — Harden current realm (no breaking changes)
- Add `chain.Emit` events to `MintNFT`, `TransferNFT`, `ListNFT`, `CancelListing`, `BuyNFT` in `posts.gno`.
- Refund excess payment in `BuyNFT` (currently requires exact amount only).
- Add `GetListingsPage` read helper and pipe-delimited output.
- Add unit tests for payment refund, listing replacement, and cancel-permissions.
- Update `render.gno` to show listing count and fee info.

### Phase 2 — GRC-721 collection + royalties
- Introduce `CollectionID` on `NFT`; add `CreateCollection`, `Approve`, `SetApprovalForAll`, `TransferFrom`.
- Add `RoyaltyBPS` field and royalty payout on `BuyNFT` (GRC-2981 style).
- Add `GetRoyalty(tokenID)` read helper.
- Keep the single-realm structure temporarily for compatibility.

### Phase 3 — Separate marketplace realm
- Create `market.gno` as a non-custodial marketplace (per section 3.2).
- Deploy collection realm and marketplace realm separately; collections register adapters with the market.
- Remove global `[]*NFT` slice from `posts.gno`; route all writes through the two realms.
- Update `web/app.js` to call both realms (`REALM_PATH` for collection, `MARKET_PATH` for marketplace).

### Phase 4 — Off-chain stack
- Deploy indexer + Postgres + API.
- Switch frontend reads to the API; keep RPC writes.
- Add IPFS pinning integration and lazy-mint UI.
- Add offers/auctions with expiration.

### Phase 5 — Production operations
- Security audit, testnet staging on `onyx-1`, then mainnet `gnoland-1`.
- Monitoring, alerts, anomaly detection.
- Documentation + SDK/CLI for partners.

---

## 9. File changes summary (target)

| File | Action | Purpose |
|------|--------|---------|
| `types.gno` | Edit | Add `CollectionID`, `RoyaltyBPS`, `Approved`, `ApprovedForAll`; collection struct |
| `posts.gno` | Edit | Split mint/list/buy into collection-aware functions; add events; refund support |
| `market.gno` | New | Non-custodial marketplace realm (List/Cancel/Buy/fee/offers) |
| `render.gno` | Edit | Realm page for collections + market stats |
| `posts_test.gno` | Extend | Tests for approval, royalty split, fee caps, listing replacement, cancel permissions |
| `web/config.js` | Edit | Add `MARKET_PATH`, indexer API base URL |
| `web/app.js` | Edit | Multi-realm calls, price breakdown UI, listing expiry, offers |
| `prod_plan.md` | New | This document |

---

## 10. Deployment notes (Onyx / mainnet)

1. Choose package paths you control, e.g. `gno.land/r/<your-namespace>/nftcollection` and `gno.land/r/<your-namespace>/nftmarket`.
2. Update `gnomod.toml` `module` and `web/config.js` `realmPath`/`marketPath` to match.
3. Deploy collection realm first, then marketplace realm; register collections with the market adapter.
4. Set `chainId`/`rpcUrl` in `web/config.js` to `onyx-1` (`https://rpc.latest.testnets.gno.land:443`) for testnet, or `gnoland-1` for mainnet.
5. Fund deployer key with GNOT for deployment gas; mint price and fees pay in `ugnot` (1 GNOT = 1,000,000 ugnot).
