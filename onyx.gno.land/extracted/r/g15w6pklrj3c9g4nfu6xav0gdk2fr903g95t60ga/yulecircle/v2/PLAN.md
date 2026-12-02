# Yule Circle build plan

A step-by-step plan to get **Yule Circle** live on the Gno.land Onyx testnet around **Friday, December 4, 2026**, then start the second entry (the farm share board) with time left before the hackathon deadline.

All times below are **America/Chicago**. The official deadline is **Thursday, December 17, 2026, 7:00 PM Chicago** (Friday, December 18, 2026, 01:00 UTC).

This plan assumes you will build with AI help. You do not need to be an experienced programmer. The items marked **you must do yourself** cannot be done by an assistant: accounts, keys, faucet, the demo video, and the DoraHacks submission.

## 1. What we checked (November 27, 2026)

### Existing Secret Santa / gift-exchange realms

Nothing like this turned up in the places we could search:

- **GitHub code search** for `santa`, `yule`, `giftee`, `gift exchange`, or `secret santa` in `.gno` files returned **no hits**. The official `gnolang/gno` repo also had none.
- **Onyx package-approval list** at [gpas.onyx.testnets.gno.land](https://gpas.onyx.testnets.gno.land/): **567** package paths walked on November 27, 2026. No path contained `santa`, `yule`, `gift`, `xmas`, `christmas`, or `secret`. Closest name collisions were unrelated `hearth*` apps (`hearthbounty`, `hearthguild`, `hearthescrow`, `hearthboard`) and many `tavern*` / `escrow` / `questboard` apps. That is why this project is not named Hearth or Tavern.
- **DoraHacks BUIDL list:** not enumerated. The public API was blocked by a human-verification page. **Unverified:** someone could have submitted a similar idea on DoraHacks without a matching on-chain package path. Recheck the [hackathon builds page](https://dorahacks.io/hackathon/gnome-tavern/buidl) before you submit.

### Toolchain used for the skeleton

- Gno toolchain **v1.8.0** (same family as the Onyx RPC we queried, which reported `build_version: v1.8.0-rc.1` on November 27, 2026).
- Official install: `curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh -s -- --version v1.8.0`
- Language version in `gnomod.toml`: `gno = "0.9"`.
- Current crossing-function syntax (the 2025 interrealm change, verified against docs and v1.8.0 examples): `func Join(cur realm, ...)` and calls written `Join(cross(cur), ...)`. Caller is `cur.Previous().Address()`. Payments use `cur.Previous().IsUserCall()` plus `unsafe.OriginSend()`. Refunds use `banker.NewBanker(banker.BankerTypeRealmSend, cur)`. Do **not** use a `cur.IsCurrent()` guard; current docs say it is always true on entry.

## 2. Name suggestions

Project names must **not** start with "Gno" and must not imply official Gno.land endorsement.

| Name | Package path segment | Why |
|------|----------------------|-----|
| **Yule Circle** (recommended, used in this folder) | `yulecircle` | Clear, seasonal, unused on Onyx at the time of the search |
| **Twelfth Circle** | `twelfthcircle` | Also unused; a little more obscure |
| **Midwinter Ring** | `midwinterring` | Also unused; less obviously "Secret Santa" |

Avoid "Hearth…" and "Tavern…" — those prefixes are already crowded on Onyx.

Local module path in this skeleton: `gno.land/r/dev/yulecircle`. When you deploy, change it to `gno.land/r/<your-g1-address>/yulecircle`.

## 3. Fairness scheme and its weakness

**Scheme: commit-reveal of each member's nonce, then a deterministic Sattolo cycle.**

1. At Join, the member publishes `commit = SHA-256(nonce)` (hex). The nonce stays with them.
2. After signup closes, each member Reveals the nonce. The contract checks that it matches the commit. They cannot swap in a different nonce.
3. The seed is `SHA-256("yulecircle-v1" || circle id || each member address and nonce, in join order)`.
4. A Sattolo shuffle of the member list is driven by that seed. That produces one big circle: everyone gives once, everyone receives once, nobody is assigned to themselves. `Draw` can be called by anyone; the result does not depend on who calls it.
5. If the reveal deadline passes and anyone has not revealed, `CancelIncomplete` refunds every deposit and the circle ends. Nobody can force a partial, biased draw.

**Known weaknesses (do not hide these in the README or demo):**

- **Assignments are public on-chain.** After reveals (and even from the published seed), anyone can recompute the full matching. Render pages do not list other people's assignments, but that is not secrecy. Gno has no VRF, and a realm cannot keep a secret. This is the same finding as [gnordle](https://github.com/moul/gnordle).
- **Liveness / griefing, not rigging:** one member can refuse to reveal and force a full refund. That stalls the circle; it does not let them pick their gifttee.
- **Organizer discretion after the confirm deadline.** If a recipient never confirms, the organizer decides whether to refund the giver or pay the recipient. A dishonest organizer can play favorites in that narrow case. The rule is written down so users know it.

## 4. What is already in this folder

A tested starter realm, not a finished product:

- `CreateCircle`, `Join`, `Leave`, `SetWishlist`, `CloseSignup`, `Reveal`, `Draw`, `MyAssignment`, `ConfirmReceived`, `ResolveUnconfirmed`, `CancelIncomplete`
- `Render` pages: home, one circle, and `c/<id>/for/<address>` for an assignment lookup
- Unit tests around the main flows, including "the draw is a single cycle" and "a code realm cannot sneak a join with someone else's coins"

On November 27, 2026, `gno test -v .` (Gno v1.8.0) reported **14 tests, all passing**.

Still to polish before you call it submission-ready (this is the week of work, not extra invention):

- Change on-chain links in `render.gno` (`basePath`) to your deployed path
- Friendlier gnoweb copy and `$help` hints
- A couple of staged demo circles so the video is easy to film
- README filled in with your live Onyx URL and GitHub URL
- Optional extras if time allows: exclusion pairs (don't match roommates), a "shipped" flag, nicer names

## 5. Day-by-day schedule

### Friday Nov 27 – Saturday Nov 28: accounts and a local run

**You must do yourself**

1. If you do not have one, create a [GitHub](https://github.com/signup) account and a new **public** empty repository (for example `yule-circle`). Do not push until the code is yours to publish.
2. Sign up on [DoraHacks](https://dorahacks.io/hackathon/gnome-tavern/) and register for Gnome Tavern. You can submit the project later; registering early is enough this weekend.
3. Install the toolchain on your computer (see README). Confirm with `gno version && gnokey version` — you want **v1.8.0**.
4. Create a **testnet** key, only for Onyx test GNOT. Do not reuse a key that holds real funds. Back up the 24-word phrase on paper, offline:

```sh
gnokey add forest-onyx
gnokey list
```

The `g1…` address in `gnokey list` is yours. You will need it for the faucet and the package path.

5. Get test GNOT at [faucet.gno.land](https://faucet.gno.land): paste your `g1…` address, pick **Onyx**, submit. The faucet is rate-limited. A deploy locks a storage deposit that can be a few tenths of a GNOT or more, so if the first drop is small, wait out the cooldown and request again.

```sh
gnokey query bank/balances/<your-g1-addr> -remote https://rpc.onyx.testnets.gno.land:443
```

**With AI help, same weekend**

- Run `gno test -v .` on this folder until it is green on your machine.
- Run `gnodev .` and click around at http://localhost:8888 so you have seen a circle page before you change anything.

### Sunday Nov 29 – Monday Nov 30: make it pleasant to use

- Tighten `Render` pages: short instructions on the home page, clearer status, your eventual package path in links.
- Add any small UX you want in the video (wishlist editing, a short "how to compute a commit" note).
- Keep tests green after every change: `gno test -v .`
- Recheck DoraHacks builds and Onyx package names for a last-minute collision.

### Tuesday Dec 1: deploy to Onyx

**You must do yourself:** sign the `addpkg` transaction with your key (you will be prompted for the key password).

1. Point the module at your namespace. From this folder:

```sh
gno mod init gno.land/r/<your-g1-addr>/yulecircle
```

Edit `render.gno` so `basePath()` returns `/r/<your-g1-addr>/yulecircle`. Re-run `gno test -v .`.

2. Deploy (this spends test GNOT for gas and a storage deposit; it does not create a mainnet key):

```sh
gnokey maketx addpkg   -pkgpath "gno.land/r/<your-g1-addr>/yulecircle"   -pkgdir .   -gas-fee 5000ugnot -gas-wanted 50000000   -max-deposit 20000000ugnot   -chainid onyx-1   -remote https://rpc.onyx.testnets.gno.land:443   forest-onyx
```

Official starter docs use `-gas-wanted 5000000`. This realm is larger than a counter, so the higher `gas-wanted` is safer. If the command fails with "out of gas", raise `-gas-wanted`. If it fails because the storage deposit cap is too low, raise `-max-deposit`. If it fails with `has not signed the required CLA`, sign at `r/sys/cla` on the testnet and retry. CLA signing was documented as **off** on every network as of the v1.8.0 getting-started guide; confirm if that error appears.

3. Wait a few seconds (official docs) and check [gpas.onyx.testnets.gno.land](https://gpas.onyx.testnets.gno.land/) for your exact package path. Official wording: if a call fails right after deploy, wait and retry; if gpas still does not know the package after a minute, ask in [Gno Discord](https://discord.com/invite/gnoland).

4. Open `https://onyx.testnets.gno.land/r/<your-g1-addr>/yulecircle` and confirm `Render` loads.

5. Create one real test circle on Onyx (use short deadlines, a tiny deposit such as `1000000` ugnot = 1 GNOT or smaller if you are low on faucet funds). Join with two other keys, or ask a friend with Adena to join. Walk through reveal, draw, and confirm once on-chain.

Useful call shape (arguments are strings/numbers in order):

```sh
# Unix seconds; example only — compute real deadlines, e.g. with: date -d '5 minutes' +%s
gnokey maketx call   -pkgpath "gno.land/r/<your-g1-addr>/yulecircle"   -func "CreateCircle"   -args "Office party"   -args "1000000"   -args "<signupUnix>"   -args "<revealUnix>"   -args "<confirmUnix>"   -gas-fee 2000ugnot -gas-wanted 5000000   -chainid onyx-1   -remote https://rpc.onyx.testnets.gno.land:443   forest-onyx
```

`Join` needs `-send 1000000ugnot` (or whatever deposit you chose) plus args for circle id, display name, wishlist, and the 64-character hex commit. Compute the commit locally with `CommitOf` (`gno test` already covers it) or any SHA-256 tool. If a flag name differs on your `gnokey`, run `gnokey maketx call -h`.

### Wednesday Dec 2: README, repo, demo video

**You must do yourself:** record the video (screen + short voiceover is enough) and push the public repo.

- Finish the README: live Onyx URL, GitHub URL, how to join a circle, the fairness/secrecy paragraph.
- Push the code to the public GitHub repo.
- Record about **two minutes**. Outline:

  1. (0:00–0:15) What it is: Secret Santa on Gno.land, deposits, one fair circle.
  2. (0:15–0:40) Create a circle on the Onyx gnoweb page or with `gnokey`. Show the three deadlines and the deposit.
  3. (0:40–1:10) Three members join (you can use three keys). Show a wishlist.
  4. (1:10–1:35) Close signup, three reveals, Draw. Show "you give to ___".
  5. (1:35–1:50) Recipient confirms; mention the deposit coming back.
  6. (1:50–2:00) Say clearly: the draw cannot be rigged, but the matching is public on-chain. Point at the repo and the Onyx URL.

  Export a normal mp4 or upload to YouTube/Stream and keep the link. DoraHacks will want that link.

### Thursday Dec 3 – Friday Dec 4: submit, then pause

**You must do yourself:** click Submit on DoraHacks.

Submission needs, from the official rules:

- Live Onyx deployment link
- Public code repository
- A real Gno realm (this project)
- README
- Demo video
- Short description (a few sentences)

Suggested short description:

> Yule Circle is a Secret Santa for groups on Gno.land. Members post a deposit and a hash of a secret, then reveal it after signup. The contract turns those reveals into a public seed and a single gift circle no one can rig, and refunds a Santa when the gift is confirmed. Assignments are fair, but they are on-chain, so they are not cryptographically secret.

Submit on Dec 3 or 4, not on deadline day. You can keep polishing the live app after you submit if DoraHacks allows updates; if you are unsure, treat the Thursday submission as the judged one and only make fixes.

### Saturday Dec 5 – Sunday Dec 14: farm share board (second entry)

Only start this after Yule Circle is deployed, documented, and submitted (or at least safely ready to submit).

Idea: a farmer lists a season share (price, number of spots, pickup place). Members pay up front and check in at each weekly pickup; someone who cannot make it can pass their share on. Gno's manifesto names farm shares as a use case. A general [subscriptions app](https://cosmicbull.net/packages/r/subscriptions/) already covers recurring payments, so this second app should lean on **pickups and check-ins**, not a generic subscription clone.

Same rules: different name (no "Gno" prefix), its own repo, its own Onyx deploy, its own README and demo video. The rules allow more than one distinct project; they ban copied or mass-produced entries.

Rough split: Dec 5–8 design + skeleton + tests; Dec 9–11 pickup/check-in flow on `gnodev`; Dec 12 deploy to Onyx; Dec 13–14 video and submit.

### Monday Dec 15 – Thursday Dec 17: buffer

- Recheck both live deployments.
- If the farm share board is not solid by Dec 15, **stop and ship only Yule Circle**. One finished entry is better than two half-finished ones.
- Do not wait until 7:00 PM Thursday to click submit.

Official later dates (Chicago, converted from the DoraHacks UTC timeline): judging Dec 18–21, winners announced Dec 21, KYC deadline Dec 22, prizes paid Dec 23–24. Winners must be 18 or older (or older if that is the age of majority where they live) and complete KYC to be paid. Prizes are in GNOT at the then-current price, or USDC where required.

## 6. Exact commands (cheat sheet)

Onyx endpoints to use consistently:

- `-chainid onyx-1`
- `-remote https://rpc.onyx.testnets.gno.land:443`
- Browser: `https://onyx.testnets.gno.land/r/<your-g1-addr>/yulecircle`
- Faucet: https://faucet.gno.land (Onyx)
- Package approval: https://gpas.onyx.testnets.gno.land/

```sh
# toolchain
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh -s -- --version v1.8.0
export PATH="$PATH:$HOME/.gno/bin"
# if gno test looks for /__w/gno/gno, also set GNOROOT to a v1.8.0 source tree (see README)

# local
cd yule-circle
gno test -v .
gnodev .

# key and faucet (testnet only)
gnokey add forest-onyx
gnokey list
gnokey query bank/balances/<your-g1-addr> -remote https://rpc.onyx.testnets.gno.land:443

# deploy (after gno mod init to your address path)
gnokey maketx addpkg   -pkgpath "gno.land/r/<your-g1-addr>/yulecircle"   -pkgdir .   -gas-fee 5000ugnot -gas-wanted 50000000   -max-deposit 20000000ugnot   -chainid onyx-1   -remote https://rpc.onyx.testnets.gno.land:443   forest-onyx

# read Render without spending gas
gnokey query vm/qrender   -data "gno.land/r/<your-g1-addr>/yulecircle:"   -remote https://rpc.onyx.testnets.gno.land:443
```

Do **not** deploy to mainnet (`gnoland-1`) for this hackathon. The rules ask for the testnet.

## 7. README outline

The repo already has a README with this shape; fill the placeholders after deploy:

1. One-paragraph pitch
2. Fairness vs on-chain transparency
3. How a circle runs (the six steps)
4. Local install, `gno test`, `gnodev`
5. Onyx URL and `addpkg` command
6. License

## 8. What Forest must do himself

- Create or use his **GitHub** account and a **public** repository, then push the code.
- Sign up on **DoraHacks** and submit the project (deployment link, repo, README, video, short description).
- Install `gno` / `gnokey` / `gnodev` on his computer.
- Create a **testnet** `gnokey` key, store the mnemonic safely, and **never** paste that mnemonic into chat.
- Request test GNOT from the **Onyx faucet**.
- Type the key password when `addpkg` and `call` ask for it.
- Record the **demo video**.
- If he wins, complete **KYC** with the organizer (that is only after Dec 21, and only if he is eligible).

An assistant can write code, run tests, draft the README and the video script, and sit with him on the commands. An assistant should not create his key, request the faucet in his name, push to GitHub for him unless he asks, or submit the DoraHacks form for him.

## 9. Unverified or time-sensitive items

- DoraHacks already-submitted BUIDLs were not listed here (site bot-protection). Recheck by hand.
- Exact gpao / package-approval delay: official getting-started says "a few seconds"; the Onyx gpas page on November 27, 2026 said passing packages are enabled automatically. If your package sits in "review" longer, use Discord rather than guessing.
- `gnokey maketx call` argument flags can vary slightly by version; use `gnokey maketx call -h` on the installed v1.8.0 binary if a flag is rejected.
- The public `latest.testnets.gno.land` host is documented as a pointer at the current testnet. This plan uses the explicit Onyx hosts so the chain id does not get mixed up.
