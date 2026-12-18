# Tavern Ledger

An on-chain guestbook and round counter for a tavern, built as a Gno realm
for the Gnome Tavern Hackathon.

## What it does
- `Sign(name, note)` — a guest signs the ledger with a short note.
- `Serve()` — the keeper logs one round served.
- `Stats()` — returns guest count and rounds served.
- `Render(path)` — gnoweb page showing the live guestbook board.

All state (guests, notes, rounds) is persisted in the realm on Gno.land.

## Realm path
`gno.land/r/g10q7hy8my2amuafvp24zjpvf9aes6edx7l4swqg/tavernledger`

## Test
```
gno test ./...
```

## Deploy
```
gnokey maketx addpkg -pkgpath "gno.land/r/g10q7hy8my2amuafvp24zjpvf9aes6edx7l4swqg/tavernledger" -pkgdir . -gas-fee 5000ugnot -gas-wanted 5000000 -chainid gnoland-1 -remote https://rpc.gno.land:443 gnome
```
