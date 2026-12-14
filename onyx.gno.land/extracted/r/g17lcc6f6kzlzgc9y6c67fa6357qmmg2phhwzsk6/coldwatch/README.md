# Coldwatch

A Gno realm that keeps a public ledger of electricity readings for cold rooms and flags abnormal consumption.

Cold rooms are the biggest power cost for small food retailers in Abidjan, and a failing compressor shows up as a jump in consumption days before the food spoils. Coldwatch makes those readings public and tamper-evident, so a site owner, a technician and an auditor see the same numbers.

## How it works
- `Register(siteName, thresholdPct)` creates a site owned by the caller. `thresholdPct` is how far above the running average a reading may go before it counts as an anomaly (0 selects the default, 50; allowed 10 to 500).
- `Report(siteName, wh)` records a reading in watt-hours. **Only the site owner can call it.** It returns `true` for an anomaly and emits an `Anomaly` event; registering emits `SiteRegistered`.
- A reading is an anomaly when the site already has 3 readings and the new one is more than the threshold above their average.
- `Render("")` lists all sites; `Render("<site>")` shows one site's readings, owner and flags.
- Limits: site name 1 to 32 characters without `| [ ] ( ) :` or newlines, reading strictly positive, at most 200 readings per site, at most 100 sites.

Limits, stated plainly: the owner is the registering address, with no transfer or recovery if that key is lost; the anomaly rule is a plain threshold, not a model; the first caller to register a name takes it.

## Run the tests
```
gno test -v .   # 4 tests
```

## Deploy
Replace the address in `gnomod.toml` with your own `g1...` address, then:
```
gnokey maketx addpkg -pkgpath "gno.land/r/<your-g1-address>/coldwatch" -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid <chain-id> -remote <rpc> <key-name>
```
Testnet: `onyx-1`, `https://rpc.onyx.testnets.gno.land:443`. Mainnet: `gnoland-1`, `https://rpc.gno.land:443`.

## Use
Register a site first with `-func Register -args "abidjan-1" -args "0"`, then report:
```
gnokey maketx call -pkgpath "gno.land/r/<your-g1-address>/coldwatch" -func Report \
  -args "abidjan-1" -args "1000" -gas-fee 2000ugnot -gas-wanted 2000000 -chainid <chain-id> -remote <rpc> <key-name>
```

## License
MIT
