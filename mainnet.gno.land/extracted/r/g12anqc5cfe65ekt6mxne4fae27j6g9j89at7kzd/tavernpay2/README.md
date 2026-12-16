# deploy-v2/ — production-only copy for `addpkg`

This directory is the exact production source for TavernPay v2:

- Realm: `gno.land/r/g12anqc5cfe65ekt6mxne4fae27j6g9j89at7kzd/tavernpay2`
- Files: `tavernpay2.gno`, `render.gno`, `gnomod.toml`
- Tests stay in `../realm-v2/` and are not deployed.

`gnokey maketx addpkg` reads the package directory with `MPUserAll` and no
test-file filter, so deploying from `realm-v2/` would ship the test file and
inflate gas/storage. Keep this directory byte-for-byte in sync with the two
production files in `../realm-v2/`; copy them, never edit here.

TavernPay v1 remains live and untouched at
`gno.land/r/g12anqc5cfe65ekt6mxne4fae27j6g9j89at7kzd/tavernpay`.
