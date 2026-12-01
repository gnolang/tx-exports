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
