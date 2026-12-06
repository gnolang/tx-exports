# Tavern Inn

Tavern Inn is a permissionless daily check-in realm for Gno.land. Choose a drink, leave a short toast, and visit on consecutive UTC days to earn Keeper Titles. Once you have checked in, you can raise a glass to another registered regular. Inn Points and Hospitality are reputation scores. The realm has no owner, payment flows, or custody features.

- Onyx Hearth · TODO-LIVE-LINK
- Onyx transaction guide · TODO-LIVE-LINK
- Smoke realm · TODO-LIVE-LINK

## How to play

Call `CheckIn(drink, note)` once per UTC day. Choose `ale`, `mead`, `cider`, `tea`, or `coffee`. An empty toast is allowed; a toast can contain up to 120 safe characters and 240 bytes. Your profile displays your most recently chosen drink.

After checking in, call `SetNickname(name)` to set a display name of 1–24 safe characters. Call `RaiseGlass(target, note)` to cheer another registered regular at most once per UTC day. Both toasts and nicknames must use valid UTF-8 and exclude control characters and Markdown link, table, and HTML delimiters.

| Action | Change |
| --- | --- |
| Check in | Gain 10 Inn Points plus your new streak, up to 14 bonus points. The first check-in is worth 11. |
| Raise a glass | The recipient gains 2 Inn Points and 1 Hospitality point. Both profiles record the cheer. |
| Miss a UTC day | The active streak expires after a full missed day. Your next check-in starts a new streak at 1, and your best streak and title persist. |

| Best streak | Keeper Title |
| ---: | --- |
| 1 | Wayfarer |
| 3 | Regular |
| 7 | Hearthkeeper |
| 14 | Tavern Legend |
| 30 | Immortal Patron |

## Gnoweb

The Hearth shows lifetime counts, today's check-ins, and the latest 10 events. The `hearth` route shows the latest 50 check-ins and cheers. The `leaderboard` route ranks the top 20 in each of Inn Points, Best Streak, and Hospitality. Higher scores rank first, and ascending Gno address breaks ties. Use `regular/<address>` to see a profile or `guide` for commands and rules. The home and profile pages link to gnoweb transaction forms.

## Command line

Set `RPC`, `CHAIN_ID`, `KEY`, `GAS_FEE`, and `GAS_WANTED` for your network and wallet. For the cheer, set `TARGET` to another registered address. These examples submit transactions; the realm requires direct wallet calls with zero attached coins. Network transaction fees can still apply.

```sh
TAVERN=gno.land/r/g1thgwltykmpr78l0z2kara986npnrwm34x5ep3n/tavern_inn

gnokey maketx call -remote "$RPC" -chainid "$CHAIN_ID" \
  -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast \
  -pkgpath "$TAVERN" -func CheckIn -args tea -args 'Good evening!' "$KEY"

gnokey maketx call -remote "$RPC" -chainid "$CHAIN_ID" \
  -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast \
  -pkgpath "$TAVERN" -func SetNickname -args 'Tea Keeper' "$KEY"

gnokey maketx call -remote "$RPC" -chainid "$CHAIN_ID" \
  -gas-fee "$GAS_FEE" -gas-wanted "$GAS_WANTED" -broadcast \
  -pkgpath "$TAVERN" -func RaiseGlass -args "$TARGET" -args 'Cheers!' "$KEY"
```

## Architecture

- An address-keyed AVL tree stores profiles. `GetRegular(address)` returns a detached `Regular` value and a presence flag. Other realms can use `IsRegular`, `EffectiveStreak`, `TitleOf`, and `Stats` to read public reputation data.
- A 50-entry ring buffer stores the latest activity in event order. The UTC day total counts every check-in, and its display list keeps the first 50 addresses. Reads reflect the UTC day immediately. The next check-in resets the stored list on rollover.
- Three bounded leaderboard caches move a regular when their score changes. Render reads at most 20 rows per ranking and uses the block clock to compute active streaks.
- Each mutator authenticates the previous realm of its crossing call and rejects a nonzero transaction coin envelope before any update. Text validation runs on write and Markdown escaping runs on read.

The sibling `tavern_smoke` realm is a counter probe for the same crossing syntax and gnoweb rendering. The local Gno v1.8.1 gating suite drives the production entrypoints with multiple callers and exact block timestamps.

## Retention roadmap

- **Three months.** Use recurring check-ins and title milestones to track return visits. If Tavern Inn is live and verified and capacity allows, try weekly participation quests in a separate `tavern_quests` realm. It would read `IsRegular` and related APIs from Tavern Inn and use no escrow.
- **Six months.** Explore seasonal quest rotations and track repeat participation across seasons. The companion realm can use Tavern Inn's public read API without changing the v1 realm.
