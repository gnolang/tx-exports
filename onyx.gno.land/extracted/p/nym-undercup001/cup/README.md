# cup: hidden dice on a public chain

`cup` lets a realm deal each player a hand nobody else can see, with no
dealer, oracle or server. Each player commits to a sha256 hash chain when they
sit down and reveals it one link at a time; a hand is rolled from the player's
next, still-hidden link and a salt that mixes everyone's last revealed link.

```go
import "gno.land/p/nym-undercup001/cup"

// When a player joins, store the tip they publish (cup.Decode checks it).
tip, err := cup.Decode(tipHex)

// When they reveal a link, check it continues their chain.
if !cup.Follows(link, last) { panic("bad link") }

// Mix every player's revealed link into the draw's salt...
salt := cup.Salt("gno.land/r/you/game:42:1", links)

// ...and when the hands come up, roll each one from its next link.
hand := cup.Roll(nextLink, salt, 5) // []int, each 1 to 6
```

Clients build the same chain off-chain with `Chain(seed, n)` (or a port of
it) and roll their own hand as soon as the salt is public. The package doc
explains why no player can see, choose or steer anyone's dice; the only move
left to a player is to never reveal, which a game should treat as forfeiting.

Used by [Undercup](/r/nym-undercup001/undercup), liar's dice on gno.land.
