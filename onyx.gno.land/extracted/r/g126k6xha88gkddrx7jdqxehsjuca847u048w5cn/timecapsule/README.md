# Capsule: on-chain time capsules (Gno realm)

**Capsule** lets anyone seal a short text message (up to 280 characters) until a chosen future block height. You can also lock some `ugnot` with it. Once that height is reached, **anyone** can reveal the capsule, and any locked coins are paid to the author.

## ⚠️ Honesty note: sealed ≠ encrypted

The message is stored **on-chain in plaintext**. Anyone can read it in the `Seal` transaction's data and in the realm's state. "Sealed" only means the realm's own views (`Render` and `GetCapsule`) hide the message until it's revealed. **Do not put secrets in a capsule.**

## Rules

- The message can't be empty and can be at most 280 characters (runes).
- `unlockHeight` must be greater than the current height and at most current height + 5,000,000.
- Only `ugnot` can be locked. Sending any other coin makes the call fail.
- `Seal` only accepts direct user calls (`gnokey maketx call`). Calls made through another realm are rejected, so the locked amount always reflects coins that actually reached this realm.
- `Reveal` works from the unlock height onward, once per capsule. Locked coins are paid to the author exactly once.

## Using it with gnokey (Onyx testnet)

Replace `<addr>` with the deployer address in the package path, and `mykey` with your key name. Check the current block height on the realm's gnoweb page before you pick an `unlockHeight`.

**Seal without coins:**

```sh
gnokey maketx call \
  -pkgpath "gno.land/r/<addr>/timecapsule" \
  -func "Seal" \
  -args "Hello, future me" \
  -args "<unlockHeight>" \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast mykey
```

**Seal and lock 5 GNOT:** add `-send "5000000ugnot"` to the command above.

**Reveal capsule 1** (anyone, once the unlock height is reached):

```sh
gnokey maketx call \
  -pkgpath "gno.land/r/<addr>/timecapsule" \
  -func "Reveal" \
  -args "1" \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast mykey
```

**Query capsule 1:**

```sh
gnokey query vm/qeval -remote https://rpc.onyx.testnets.gno.land:443 \
  -data "gno.land/r/<addr>/timecapsule.GetCapsule(1)"
```

A query isn't a signed call from the author, so a sealed message shows as `<sealed>`. If your node won't evaluate a realm-crossing function through `qeval`, use the rendered view instead:

```sh
gnokey query vm/qrender -remote https://rpc.onyx.testnets.gno.land:443 \
  -data "gno.land/r/<addr>/timecapsule:capsule/1"
```

**Web view:** https://onyx.testnets.gno.land/r/<addr>/timecapsule. Each capsule has a detail page at `:capsule/<id>`.

## Deploying

1. **Create a key:**
   ```sh
   gnokey add mykey
   gnokey list   # note your g1... address
   ```
2. **Get testnet funds** from https://faucet.gno.land. You have to solve an hCaptcha in a browser.
3. **Check your balance:**
   ```sh
   gnokey query bank/balances/<your g1 address> -remote https://rpc.onyx.testnets.gno.land:443
   ```
4. **Set the module path.** Replace `g1PLACEHOLDER` in `gnomod.toml` with your address. Also set `realmPkgPath` in `timecapsule_test.gno` to the same full path.
5. **Publish the package:**
   ```sh
   gnokey maketx addpkg \
     -pkgpath "gno.land/r/<addr>/timecapsule" \
     -pkgdir . \
     -gas-fee 5000ugnot -gas-wanted 5000000 \
     -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
     -broadcast mykey
   ```
6. **Wait for approval.** New packages on Onyx stay inert until the automatic package approver (GPAS) enables them. Calls and renders won't work until then.

## Local development

Use the Gno toolchain **v1.8.1**. The special `testing` helpers (`SetHeight`, `SetRealm`, `IssueCoins`, …) only exist under `gno test`:

```sh
GNOROOT=/path/to/gno gno test -v .
```

The tests use only the standard `testing` package, with no external `gno.land/p` imports. They cover: hiding the message from others, revealing too early, revealing at the unlock height, paying out locked coins, input validation, double reveal, and not-found handling.
