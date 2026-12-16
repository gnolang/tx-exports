# The Day 100 Tavern

A guestbook that only Day 100 badge holders can sign.

It's a small example of building on the Day 100 badge. The tavern keeps no
member list of its own. Each time someone signs, it asks the Day 100 realm
whether they hold a badge:

```go
import "gno.land/r/nym-finney001/day100"

serial, _, ok := day100.BadgeOf(addr)
if !ok {
	panic(ErrNoBadge)
}
```

One import and one call are enough. Any realm can gate a feature on the
badge the same way.

## Sign

Claim your Day 100 badge first, then call `Sign` from your wallet:

```
Sign("Here since day 3. Ship it!")
```

- Each badge holder has one message, up to 280 characters.
- Calling `Sign` again rewrites your message and marks it as edited.
- Line breaks are folded into spaces.

The realm's page lists messages newest first, 20 per page. Each message shows
the signer's badge number, their gno.land username (if they have one) and the
day they claimed the badge.

## Read

| Function | Returns |
|---|---|
| `HasSigned(addr)` | whether the address has left a message |
| `EntryOf(addr)` | a copy of its entry |
| `Count()` | how many badge holders have signed |
| `Newest(skip, n)` | a page of entries, newest first |

## Rules the code enforces

- **Badge holders only.** The check goes through the Day 100 realm on every
  call, so it can't drift out of step with the badges.
- **Wallets only.** Calls made through other realms are refused.
- **Safe to display.** Messages are escaped before they're shown, so a
  message can't add links, images or headings to the page.
- **Owner moderation, nothing more.** The owner can hide a message that
  breaks the rules, or show it again. A hidden message stays hidden even if
  its author rewrites it. The owner can't write or change anyone's message.

*An independent project made for the Gnome Tavern hackathon. Not affiliated
with gno.land or NewTendermint.*
