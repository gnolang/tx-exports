# ArisanKu — Status

- Stage 1: Gno v1.8.0 toolchain (~/.gno/bin), testnet builderkey, address g1vvq0y874epwe4mwmje76mj4lcg7eka02x55gvj
- Stage 2-3 DONE 11 Dec: realm arisanku.gno (New/Join/Start/Claim/Render, chain/banker API, ClaimRound sends from cur.Address()), filetest green verified by Muse: create, insufficient-deposit panic, 2 joins with real coin transfers, start, claim round 1+2, final Render Completed. `GNOROOT=~/.gno/gno-src gno test .` => ok.
  - Root cause of claim panic: filetest SetOriginSend only simulates envelope; coins must actually SendCoins caller->realm before Join (wugnot pattern).
- README.md written.
- Deploy BLOCKED on faucet: builder address account null on Onyx (checked RPC abci_query 11 Dec), faucet https://faucet.gno.land requires hCaptcha (her tap or parent browser). 100 GNOT plenty.
- gnokey direct RPC fails TLS via VM proxy; curl RPC works. Deploy may need local RPC proxy workaround.
- No DoraHacks registration/submission yet. Close 18 Dec 08:00 WIB.
