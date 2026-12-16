# scene: what a room looks like

`gno.land/p/nym-warren001/scene/v1`

A Warren room is drawn from a short spec it hands the world in
`kit.Spec.Scene`. The world checks the spec when the room registers (or calls
`world.UpdateRoom`), stores it, and draws it on every look without calling the
room. Scenes are data, never code.

```
bg=brick;floor=carpet;prop=bookshelf@0,0;prop=lever@3,2;light=candle@7,3
```

## The grid

The room is 12 × 8 tiles of 16 pixels: `x` is 0 to 11 from the left, `y` is 0
to 7 from the back, and row 0 is the back wall. One prop or light per cell.

These twelve cells are kept for exits, because a spec cannot know which exits
its room will get, so nothing may stand on them:

| Exit | Cells |
|---|---|
| north (a doorway in the back wall) | (5,0) (6,0) |
| named exits (arches in the back wall) | (1,0) (3,0) (8,0) (10,0) |
| up (a ladder) | (1,1) |
| west, east | (0,4), (11,4) |
| down (a trapdoor) | (10,6) |
| south | (5,7) (6,7) |

## Exits

Any exit that is not a compass point, `up` or `down` (`cellar`, `garden`,
`in`, `northeast`) is drawn as an arch labelled with its name, so a room can
show up to twelve of them. They take, in the order the exits are listed, the
first free slot of:

1. the back-wall arches (1,0) (3,0) (8,0) (10,0);
2. then the cells of the compass exits the room does not have: west (0,4),
   east (11,4), up (1,1), down (10,6), south (5,7) (6,7), north (5,0) (6,0).

Every slot is an exit cell, so an arch never lands on a prop. A room with more
named exits than free slots draws all but the last slot's worth and puts a
gold `+N more` arch on the last slot; its `<title>` says `N more exits: a, b`
(it lists the names the room kept, up to twelve in all). A name repeated in
the list is drawn once; an empty name is skipped.

Labels are at most 8 letters (the arch's `<title>` keeps the whole name). Two
arches side by side in one row split the row between them at the midpoint,
two pixels short each side, and a label is cut to the letters its share
holds, so names never run together. Nobody is placed beside an arch on the
floor, where its label would cover them.

## The spec

Clauses separated by `;`, no spaces, at most 512 bytes and 24 clauses.

- `bg=` the wall: `stone` (the default), `brick`, `wood`, `cave`, `hedge`,
  `stars`.
- `floor=` the floor: `wood` (the default), `stone`, `moss`, `tile`,
  `carpet`, `sand`.
- `prop=[name:]sprite[.state]@x,y` places a prop.
- `light=[name:]sprite[.state]@x,y` places a light (a candle, torch or
  lantern; a light written as `prop=`, or a prop as `light=`, is refused).

A name is a letter and then up to 11 letters or digits. It defaults to the
sprite's, and names are unique, so two bookshelves need one named:
`prop=bookshelf@0,0;prop=s2:bookshelf@2,0`. The name is how the room refers
to the piece: `kit.Say(...).Show("lever", "down")` changes the state of the
piece named `lever` for everyone, and `ctx.State("lever")` reads it.

## Sprites

With states (the first is the default; `chest` and `chest.closed` are the
same):

| Sprite | States |
|---|---|
| `lever` | `up`, `down` |
| `chest` | `closed`, `open` |
| `door` | `closed`, `open` |
| `book` | `closed`, `open` |
| `crystal` | `dim`, `glow` |
| `window` | `day`, `night` |
| `cauldron` | `cold`, `bubbling` |
| `gear` | `still`, `turning` |
| `portal` | `dormant`, `active` |
| `candle`, `torch`, `lantern` (lights) | `lit`, `out` |

| `warden` | `awake`, `asleep` |
| `cat` | `asleep`, `awake` |
| `owl` | `awake`, `asleep` |

Without states: `altar`, `anvil`, `banner`, `barrel`, `bed`, `bookshelf`,
`chair`, `clock`, `crate`, `fountain`, `frog`, `globe`, `key`, `map`, `mole`,
`mushroom`, `noticeboard`, `pipe`, `plant`, `rock`, `rug`, `signpost`,
`skull`, `statue`, `table`, `telescope`, `well`, `wisp`.

Lit lights, bubbling cauldrons, glowing crystals, active portals and the wisp
cast a pool of light; gears turn, cauldrons bubble and flames flicker.

The folk and creatures are props like any other (a room names them and
changes their state with `Show`):

- `warden`: the keeper of the commons, a bearded old keeper in a navy cap
  with a gold badge and a brown coat, holding a red ledger and a brass
  lantern. Nothing like a player (players are hooded and tinted, the warden
  has a face, a beard and fixed colours). `asleep` closes the eyes, dims the
  lantern and floats a `z` that blinks.
- `cat`: `asleep` (the default) is a curled ginger loaf with a blinking `z`;
  `awake` sits up, green-eyed.
- `owl`: `awake` on its perch, big gold eyes; `asleep` with its eyes shut and
  a blinking `z`.
- `frog`, `mole` (in its dirt mound) and `wisp` (a small pale flame with eyes
  that bobs over its shadow and glows) have no states.

## People

Players in the room are drawn as tinted avatars with their names. The first
`MaxPeople` (8) names are drawn; the rest are a gold `+N` badge in the
bottom-right corner. Who stands where, and in what colour, depends only on who
is drawn, never on the order they are listed in:

- A name's hash is FNV-1a (32-bit) of its bytes. Its tint is
  `tints[(hash >> 16) % 12]`, of twelve bright colours: `#e0603a #5f9a4e
  #f2b84b #b07ad8 #7fb8d8 #e88aa8 #d9c9a8 #4fc0a8 #a6d64e #4f86e0 #d45fb4
  #f2efe6`. Two people can share a tint; their name labels tell them apart.
- Its home is floor cell `12 + hash % 84` (x = that % 12, y = that / 12).
- People are placed in the order of their hashes. Each stands at home if it
  is free, clear of everyone placed before (no one in the eight cells round
  it), clear of an arch's sides, and under neither a piece nor an exit (the
  name label covers the bottom of the cell above). Otherwise at the first
  such cell within two cells of home, nearest first; then the first such
  cell after home, row by row round the floor; a room too crowded for that
  takes the first free cell clear of everyone, then the first free cell, and
  at last home.
- No one ever stands on an exit cell or a piece.

So someone alone in a room always stands in the same place, a newcomer never
moves the people whose hashes come before theirs, and the web client draws
the same room from the same list.

## Checking a spec

`scene.Validate(spec)` returns `""` or the reason, with the clause number:
`clause 4: cell 5,0 is kept for exits`, `clause 2: unknown floor "grass"
(want wood, stone, moss, tile, carpet, sand)`,
`clause 6: name "bookshelf" is already used (tell them apart with
prop=name:bookshelf@x,y)`. `scene.SVG(spec, state, exits, people)` draws it,
and never panics. `scene.Sprites()`, `scene.Walls()`, `scene.Floors()` and
`scene.States(sprite)` list the vocabulary.

## What it costs

A scene change (`Show`) costs the player who causes it more than plain text,
because the world checks the new state against the spec with `ValidState`.
Measured on a local node, a realm call that does nothing but that check
costs about 2.1M gas for a one-prop spec, 2.8M for the typical 10-piece room
and 4.0M for a full 24-clause one, of which about 1.0M is the cost of any
call: the fewer clauses, the cheaper. Drawing a room (`SVG`) in a call costs
about 5.0M gas for the typical room and 10.3M for the heaviest one
(`z_worst_filetest.gno`; the filetest goldens count only execution, 2.9M and
10.1M).

The package declares no variables: the art and the vocabulary are code
(switches generated into `sprites_gen.gno`), so a call loads no tables from
the store, and a new sprite adds code to deploy but no storage deposit. The
package itself takes about 21 KB of deposit.

The web client draws the same bytes from the same spec
(`web/src/scene/scene.ts`, held to this package by a generated parity test).
