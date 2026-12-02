# Yule Circle

A Secret Santa app for [Gno.land](https://gno.land). A group opens a circle with a signup deadline and a small GNOT deposit. Members join, then everyone reveals a secret they committed to at signup. Those reveals are hashed into a public seed, and the seed is used to draw one fair gift circle: everyone gives once, everyone receives once, and nobody is assigned to themselves.

This is a [Gnome Tavern Hackathon](https://dorahacks.io/hackathon/gnome-tavern/) project. The name does not start with "Gno" and is not an official Gno.land product.

## What is fair, and what is not secret

The draw is **fair**. A member picks a secret nonce, publishes only its hash when they join, and reveals the nonce after signup closes. They cannot change the nonce later, so they cannot steer the matching after seeing other people. The assignment is a single cycle (a Sattolo shuffle) derived from a public seed.

The matching is **not cryptographically secret**. Gno realm source and state are public. Anyone who reads the chain, the transactions, or the published seed can recompute who gives to whom. The pages try not to advertise other people's assignments, but that is only a courtesy. This is a known limit of the chain, not a bug we can honestly paper over. [gnordle](https://github.com/moul/gnordle) reached the same conclusion: a realm cannot keep a secret, and Gno has no VRF today.

If someone refuses to reveal by the deadline, the circle is cancelled and every deposit is refunded. That person can stall a circle, but they cannot rig a completed draw.

## How a circle runs

1. **Create.** The organizer calls `CreateCircle` with a name, a deposit in `ugnot` (1 GNOT = 1,000,000 ugnot), and three Unix-second deadlines: signup, reveal, and confirm. The organizer is not enrolled automatically.
2. **Join.** Each member sends exactly the deposit and a display name, optional wishlist, and `commit = CommitOf(nonce)`. Keep the nonce private until reveal. You can `Leave` and get the deposit back while signup is still open.

   On [gnoweb](https://onyx.testnets.gno.land) with the Adena wallet, open the **Actions** tab and find `CommitOf` (it is a public, non-crossing function, so it is evaluated as a free read-only query). Type your nonce; the hex appears in the live **Result** box, or click **Eval**. Do not click **Execute** on `CommitOf`, or the nonce would be broadcast in a transaction. Then call `Join` with that hex and attach the exact deposit.
3. **Close signup.** The organizer may close early once there are at least three members. After the signup deadline, anyone may close it.
4. **Reveal.** Each member publishes their nonce. It must match the commit from step 2.
5. **Draw.** Anyone may call `Draw` after everyone has revealed. The result does not depend on who calls it.
6. **Give the gift, then confirm.** The recipient calls `ConfirmReceived`, which refunds their Santa's deposit. After the confirm deadline, the organizer can `ResolveUnconfirmed` for any gift that was never confirmed: refund the giver, or pay the deposit to the recipient if the giver ghosted.

If signup ends with fewer than three members, or the reveal window ends without every nonce, anyone may call `CancelIncomplete` and all deposits are refunded.

## Browse and try it locally

Install the Gno toolchain (v1.8.0, the version this repo was tested against):

```sh
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh -s -- --version v1.8.0
export PATH="$PATH:$HOME/.gno/bin"
```

If `gno test` complains about a missing `/__w/gno/gno` path, point it at a v1.8.0 source tree:

```sh
# one-time, official source tag
curl -fsSL -o /tmp/gno-v1.8.0.tar.gz https://github.com/gnolang/gno/archive/refs/tags/v1.8.0.tar.gz
mkdir -p "$HOME/.gno/src"
tar -xzf /tmp/gno-v1.8.0.tar.gz -C "$HOME/.gno/src" --strip-components=1
export GNOROOT="$HOME/.gno/src"
```

Then:

```sh
gno test -v .
gnodev .
```

Open [http://localhost:8888](http://localhost:8888) and click into `gno.land/r/dev/yulecircle`.

## Deploy (Onyx testnet)

Do this from your own machine, with your own key. Page links are derived at runtime from the realm's package path, so you do not edit `render.gno` when the path changes. Packages on Gno are immutable, so a new version is a new path (for example `yulecircle2`).

Run `gno test -v .` first, while `gnomod.toml` is still `gno.land/r/dev/yulecircle`. Then set the module path to your address-based namespace so it matches `-pkgpath`:

```sh
# after tests pass; replace the address if needed
# macOS sed needs the empty '' after -i
sed -i '' 's|gno.land/r/dev/yulecircle|gno.land/r/<your-g1-address>/yulecircle2|' gnomod.toml
```

Get test GNOT from [faucet.gno.land](https://faucet.gno.land) (pick Onyx). Then:

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/yulecircle2" \
  -pkgdir . \
  -broadcast \
  -gas-wanted 100000000 \
  -gas-fee 1000000ugnot \
  -max-deposit 20000000ugnot \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  <your-key-name>
```

Wait a few seconds for package approval ([gpas on Onyx](https://gpas.onyx.testnets.gno.land/) lists the verdict). Then browse:

`https://onyx.testnets.gno.land/r/<your-g1-address>/yulecircle2`

## License

MIT, unless you choose another license before you publish the repo.
