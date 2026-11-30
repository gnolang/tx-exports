# deploy/ — production-only copy for `addpkg`

`gnokey maketx addpkg` reads the pkgdir with `MPUserAll` (no filter), so
deploying straight from `realm/` would ship `tavernpay_test.gno` (37,615 B) on
chain: first deploy attempt from `realm/` failed simulation with gas used
86,526,938 (suggested gas-wanted 90,853,285) vs 20,000,000 wanted. This dir
holds ONLY the production files (tavernpay.gno + render.gno + gnomod.toml);
tests stay in `realm/` as the source of truth and are NOT deployed. Keep this
dir in sync with `realm/` (copy, never edit here).
