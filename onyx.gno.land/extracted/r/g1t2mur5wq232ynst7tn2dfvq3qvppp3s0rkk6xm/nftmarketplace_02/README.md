# Gno NFT Marketplace

This project replaces the original minisocial example with a Gno realm and browser client for minting NFTs and trading them through fixed-price listings.

## Features

- Mint NFT records with image and metadata URIs hosted on HTTPS or IPFS.
- Pay a fixed mint price of 1 GNOT in addition to the transaction's network gas. The mint payment goes to the address that deploys the realm.
- Transfer NFTs, create/cancel fixed-price listings, and buy listed NFTs with atomic GNOT settlement.
- Connect to Adena and sign transactions from the browser client.
- Retain the original minter on each NFT; marketplace commissions and royalty payouts are not part of this version.

## Run locally

Start the local Gno development chain from this directory:

```powershell
gnodev .
```

In another terminal, serve the browser app:

```powershell
python -m http.server 5173 --directory web
```

Open `http://localhost:5173`. To use a local chain, set `chainId` to `dev` and `rpcUrl` to the local RPC address in `web/config.js`, then configure Adena for that chain.

## Deploy to Onyx testnet

1. Use a package path you control. Update the `module` value in `gnomod.toml` and `realmPath` in `web/config.js` to the same value, for example `gno.land/r/<your-namespace>/nftmarketplace`.
2. Select the Onyx testnet (`onyx-1`) in Adena and get test GNOT from [Faucet Hub](https://faucet.gno.land).
3. From this directory, deploy the realm with your local Gno key:

```powershell
gnokey maketx addpkg `
  -pkgpath "gno.land/r/<your-namespace>/nftmarketplace" `
  -pkgdir . `
  -chainid onyx-1 `
  -remote https://rpc.latest.testnets.gno.land:443 `
  <key-name>
```

4. Set `chainId` to `onyx-1`, `rpcUrl` to `https://rpc.latest.testnets.gno.land:443`, and `realmPath` to your deployed package path in `web/config.js`. Serve `web/` over HTTP(S), connect Adena to Onyx, and check that the client displays the same chain before submitting a transaction.

Marketplace purchases transfer the listed GNOT amount to the seller; the buyer also pays transaction gas. The app does not upload image or metadata files: provide URIs from an off-chain host or IPFS pinning service.
