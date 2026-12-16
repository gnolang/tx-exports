# Gnome Tavern board

A small message board that lives on gno.land as a realm. Anyone can leave a note; every note
records the address that posted it, and the board renders as markdown in gnoweb.

Built for the Gnome Tavern Hackathon (Gno.land, on DoraHacks).

## What it does

- `Post(cur realm, body string) int` leaves a note and returns the new number of notes. It
  refuses an empty note and anything longer than 280 characters.
- `Count() int` returns how many notes the board holds.
- `Render(path string) string` shows the whole board, or one note when the path is a number.

The author of a note is taken from `cur.Previous().Address()`, so a note cannot claim to be
from someone else.

## Files

- `tavern.gno` - the realm.
- `gnomod.toml` - module path `gno.land/r/g1ga5375k5sul8zc399hpf3rh8d027x29ln6sfqm/tavern`.

## Deploy

```bash
gnokey maketx addpkg \
  -pkgpath gno.land/r/g1ga5375k5sul8zc399hpf3rh8d027x29ln6sfqm/tavern \
  -pkgdir . \
  -gas-fee 50000000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <keyname>
```

## Call it

```bash
gnokey maketx call \
  -pkgpath gno.land/r/g1ga5375k5sul8zc399hpf3rh8d027x29ln6sfqm/tavern \
  -func Post -args "a note" \
  -gas-fee 1000000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <keyname>
```

Read it back without spending gas:

```bash
gnokey query vm/qrender \
  -data "gno.land/r/g1ga5375k5sul8zc399hpf3rh8d027x29ln6sfqm/tavern:" \
  -remote https://rpc.onyx.testnets.gno.land:443
```

## Tested

The realm was compiled and exercised on a local `gnodev` dev chain before any network deploy: a
`Post` call wrote a note, and `Render` then listed it with the poster's address. The deployment
to the onyx testnet is recorded in this repository once it has happened.

## Licence

Apache-2.0.
