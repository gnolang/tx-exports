# 🍺 Tavern Board

A quest board at the gnome tavern — built for the **Gnome Tavern Hackathon** (Gno.land, Dec 2026).

Post a quest, stake a reward in GNOT, and let a fellow gnome claim it. Rewards are held in **escrow by the realm** and released only when the poster confirms the work is done. The board also keeps tavern notes, counts mugs served, and accepts tips for the keeper.

- **Live on testnet:** `https://onyx.testnets.gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard` *(deploy pending faucet funding — see [docs/DEPLOY_ONYX.md](docs/DEPLOY_ONYX.md))*
- **Realm path:** `gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard`
- **Hackathon:** [Gnome Tavern Hackathon on DoraHacks](https://dorahacks.io/hackathon/gnome-tavern/detail) — submission deadline **18 Dec 2026, 08:00 WIB**

## How it works

1. **Poster:** `PostQuest("title", "details")` with `-send <reward>ugnot` (minimum 1000ugnot). The reward is locked in the realm.
2. **Hunter:** `ClaimQuest(id)` takes an open quest (the poster cannot claim their own).
3. **Poster:** `CompleteQuest(id)` releases the escrowed reward to the hunter. Or `CancelQuest(id)` refunds an unclaimed quest.
4. **Hunter:** `UnclaimQuest(id)` gives a claimed quest back to the board.
5. **Anyone:** `PostNote(text)` pins a message, `ServeMug()` serves a mug, `TipTavern()` tips the keeper with `-send <amount>ugnot`.

Everything is readable for free on gnoweb — open the live link above and the board renders as Markdown with stats, open/claimed/completed quests, a leaderboard, and notes.

## Safety

- Functions that move coins only accept **direct user calls** (`maketx call`) and read the sent amount from `unsafe.OriginSend`, so a payment can never be faked through an intermediate realm (the pattern from Gno's official `atomicswap` example).
- Escrow payouts use `banker.BankerTypeRealmSend`, which can only spend this realm's own coins.
- Input is bounded (title ≤ 80 chars, details ≤ 500, notes ≤ 280, max 200 quests / 200 notes) so on-chain state cannot grow without limit.

## Try it (testnet Onyx, chain `onyx-1`)

```bash
# Post a quest with a 5000ugnot reward
gnokey maketx call -pkgpath "gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard" -func PostQuest -args "Fix the tavern sign" -args "Repaint the wooden sign by the door." -send 5000ugnot -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

# Claim quest #1, then the poster completes it to release the reward
gnokey maketx call -pkgpath "gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard" -func ClaimQuest -args 1 -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

# Pin a note, serve a mug, or tip the keeper
gnokey maketx call -pkgpath "gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard" -func PostNote -args "Best mead on the chain!" -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
```

## Develop

```bash
gno test -v .   # 12 tests: escrow flow, refunds, access control, render
gno fmt ./...
gno lint ./...
```

Toolchain: Gno **v1.8.0** (Go ≥ 1.25.9). See [docs/LOCAL_DEPLOY_PROOF.md](docs/LOCAL_DEPLOY_PROOF.md) for the full local verification log (12/12 tests + end-to-end transactions on a local `gnoland` chain, including an exact +5000ugnot escrow payout).

## License

MIT
