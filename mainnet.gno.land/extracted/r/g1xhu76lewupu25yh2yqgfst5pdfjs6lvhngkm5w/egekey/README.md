# EgeKey device registry realm

An on-chain registry for EgeKey hardware wallet devices.

EgeKey is a hardware wallet prototype built on an ESP32-S3 with an NXP SE050 secure element.
- The device's key is generated inside the secure element, or imported into it from a recovery phrase made on the device. It never leaves the secure element.
- The device parses each transaction itself, shows it on its screen, and signs only after a physical button hold.

Source: https://github.com/emresensoy/egekey-gno-realm (the realm is in `realms/egekey`).

| Network | Path |
|---|---|
| onyx-1 (testnet) | `gno.land/r/g1xhu76lewupu25yh2yqgfst5pdfjs6lvhngkm5w/egekey`, submitted in tx `AD701DB697783647C74C873C014775618690D17DC1992DE0F2BDC0631925E3E2` (block 1831318) |
| onyx-1 (testnet, first submission) | `gno.land/r/nym-emresensoy013/egekey`, tx `7C2441DE5CE7024737F812F6F54E793DA29530B6B4048BA7DB226D89348F484A` (block 1799785) |
| gnoland-1 (mainnet) | `gno.land/r/g1xhu76lewupu25yh2yqgfst5pdfjs6lvhngkm5w/egekey` |

## API

| Function | Caller | Effect |
|---|---|---|
| `Register(cur, pubKeyHex, owner, label)` | the device, by a direct MsgCall | Adds a `pending` record. The realm checks `bech32("g", RIPEMD160(SHA256(pubkey))) == caller`, so the registered key provably signed the tx. Code realms and MsgRun are refused. |
| `Accept(cur, deviceAddr)` | the named owner | `pending` → `active` |
| `Revoke(cur, deviceAddr)` | the device or the owner | → `revoked`, final |
| `Status`, `OwnerOf`, `PubKeyOf`, `Counts` | anyone | read-only queries |
| `Render` | gnoweb | Dashboard with counts and the latest 50 devices; `:device/<addr>` detail page |

The realm refuses duplicate registrations and re-registration after a revoke.
- Labels are limited to `[A-Za-z0-9 ._-]`, 32 characters at most, and pass through `sanitize.InlineText`.
- The VM has no RIPEMD-160, so `ripemd160.gno` implements it in Gno; it is tested against the official vectors.

**What a registration proves:**
- **Key ownership: yes.** The registered public key signed the tx.
- **Owner consent: yes.** The named owner must `Accept` the device.
- **Hardware attestation: no.** Nothing on chain proves that the key lives in an SE050 or in an EgeKey device.

## Dependencies

- `gno.land/p/nt/avl/v0`
- `gno.land/p/nt/markdown/sanitize/v0`
- `gno.land/p/nt/uassert/v0` (tests only)

The realm has no admin keys, holds no coins and has no upgrade path.

## Tests

```
gno test -v .   # gno v1.8.1: 6/6 PASS
gno lint .
```

On a local gnodev chain (v1.8.1):

| Tx | Gas used | Storage |
|---|---|---|
| addpkg | 37.2M | 24,742 B |
| Register | 10.8M | 3,547 B |
| Accept | 3.9M | 24 B |
| Revoke | 3.9M | 70 B |

These negative cases were refused as expected:
- duplicate Register;
- Accept sent by the device;
- Register with a foreign pubkey;
- a second Revoke;
- Register through MsgRun.

## License

MIT, see LICENSE.
