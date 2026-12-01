# ShiftCover

ShiftCover is a public shift handover board deployed as a Gno.land realm. A worker posts a shift they cannot cover, a second address claims it, and the poster confirms the handover. The realm records each transition on chain and renders open shifts in gnoweb. It holds no coins and asks for no personal data.

Built for the [Gnome Tavern Hackathon](https://dorahacks.io/hackathon/gnome-tavern/detail). This is an independent community project, not an official Gno.land service.

## Live deployment

Deployment: **pending testnet funding**. The deployment link and a transaction-backed example will be added after a successful Onyx deployment. Do not treat the local tests below as proof of deployment.

Realm path: `gno.land/r/g1mmauvurr863nsghrpzq2nhsmgejd3cmpg7ry7a/shiftcover`

## Workflow

1. `PostShift(date, shift, note, expiresUnix)` creates an **Open** post. The poster comes from the signed caller, not a supplied address.
2. Another address calls `ClaimShift(id)`, changing it to **Claimed**.
3. The original poster calls `ConfirmHandover(id)`, changing it to **Done**. The poster can also call `CancelPost(id)` while the post is Open or Claimed.
4. `Render("")` lists up to 20 latest unexpired Open posts. `Render("post/1")` shows one post. `GetPost(id)` exposes a read-only tuple for integrations.

Posting a past claim deadline, claiming your own post, claiming twice, or confirming as the wrong address fails. The deadline closes **new claims**; a claim made before it can still be confirmed while its record is retained. Notes are public. Do not put names, phone numbers, or other private data in them.

## Run tests locally

Use Gno CLI v1.8.0 and its matching [source tree](https://github.com/gnolang/gno/tree/v1.8.0) for the standard library. Prebuilt CLI releases may have a build-time `GNOROOT` that does not exist on your machine; point it to the matching checkout.

```sh
git clone --depth 1 --branch v1.8.0 https://github.com/gnolang/gno.git ../gno-sdk
export GNOROOT="$(cd ../gno-sdk && pwd)"
gno fmt -diff .
gno lint .
gno test . -v
```

Eight unit tests cover the full transition path, caller permissions, claim deadlines and per-address caps, slot recycling, and Markdown sanitization. Tests run in a mocked GnoVM; the live realm is verified separately.

## Deploy on Onyx

The official [network table](https://docs.gno.land/resources/gnoland-networks/) lists Onyx as `onyx-1` with RPC `https://rpc.onyx.testnets.gno.land:443`. Obtain test GNOT at the [official faucet](https://faucet.gno.land/). Keep the `gnokey` passphrase and recovery material private. The key is for testnet development only.

```sh
gnokey add shiftcover
gnokey maketx addpkg \
  -pkgpath gno.land/r/g1mmauvurr863nsghrpzq2nhsmgejd3cmpg7ry7a/shiftcover \
  -pkgdir . -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -gas-fee 100000ugnot -gas-wanted 10000000 shiftcover
```

After a successful transaction, open `https://onyx.testnets.gno.land/r/g1mmauvurr863nsghrpzq2nhsmgejd3cmpg7ry7a/shiftcover`. Use a separate funded key for the claimer. For example, from the repo directory:

```sh
gnokey maketx call \
  -pkgpath gno.land/r/g1mmauvurr863nsghrpzq2nhsmgejd3cmpg7ry7a/shiftcover \
  -func PostShift -args 2026-12-03 -args night -args 'Need a cover' -args 1796342400 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -gas-fee 100000ugnot -gas-wanted 10000000 shiftcover
```

The expiration timestamp must be in the future and within 30 days at call time. Use `date -u -d '+1 day' +%s` on Linux to generate one. `ClaimShift`, `ConfirmHandover`, and `CancelPost` each accept a single integer ID.

## Design and limits

- The realm stores at most 500 posts and accepts at most three unexpired Open posts per address. When full, it reuses the oldest Done or Cancelled slot, or a slot 30 days after its claim deadline. IDs never repeat. Older history can disappear after recycling. If 500 retained posts are still active, new posts wait until a slot becomes available. A later release can shard boards by team.
- The claim deadline is evaluated when a post is claimed or rendered. There is no background scheduler. A claim made before the deadline can still be confirmed later **while its record is retained**. At capacity, even a Claimed post can be recycled 30 days after its deadline; confirmation then becomes impossible. Teams should confirm promptly.
- Dates and shift names are display text, not calendar validation. The signed addresses are the source of identity.
- Rendered user text is escaped with Gno's Markdown sanitizer; paths are parsed as integer post IDs.
- No on-chain payment, team membership, notifications, or private scheduling is provided.

## License

MIT. See [LICENSE](LICENSE).
