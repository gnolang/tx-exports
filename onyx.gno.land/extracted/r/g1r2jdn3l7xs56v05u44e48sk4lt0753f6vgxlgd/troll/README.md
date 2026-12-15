# troll

A coin is a user. The user is a coin.

Each address mints one coin. That coin is their page: a name, a ticker, and a picture. The creator can replace that picture, or add text under it. Other people can read the page, buy the coin, and leave a short note.

Realm: `gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/troll`

On Onyx, after it is uploaded: https://onyx.testnets.gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/troll

The picture page is not this folder. From the folder above this one, run `python3 serve.py` and open http://127.0.0.1:8787/ . The page writes the `gnokey` command. You paste it. The page does not spend for you.

## Mint

One address, one coin. A second mint from the same address is refused.

- The name can be up to 16 characters. Names may repeat.
- The ticker is 2 to 6 letters or digits. Tickers cannot repeat.
- The picture is plain text, up to 4000 characters, 80 characters on a line.

A full mint sends 11 gnot the first time. You receive 100 of your own coin and up to 100 more, shared across at most eight coins minted just before yours. That is nine coins in all, counting yours. If a coin in that group is already too expensive to buy a whole one, it is left out. If none of them fit, you receive 200 of your own.

A small mint sends less and receives 7 of your own coin only. The page shows the amount the realm is asking for. Later mints cost more as the pool follows its growth line. Pay the amount in the command, not an old number from this file.

Each mint also registers the coin as a GRC20. The path is `gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/troll.TICKER`. Another realm, including GnoSwap, can transfer that coin. Opening a pool there is a separate step and costs 100 GNS. Coins sent straight to this realm do not join the pool.

## The pool

Selling a coin back pays its redeem value: the shared baseline, plus whatever that ticker has earned above it. Buying from the pool costs more than that redeem value. The gap is the spread.

A standing buy or sell is only allowed in steps of 0.1 gnot. The realm fills the cheapest side first, whether that is another person's order or the pool.

## Notes and letters

Only the owner can change a coin's page. Anyone who has minted can write on the common board. That costs one of their own coin, and the coin is burned. Their ticker is attached. Starting the text with `coin:CAT` files it under that coin as well. The match ignores case.

A letter is encrypted in the browser. The realm stores the scrambled text and the creator's public key. It cannot read the letter. The key that opens it is not the key that spends gnot.

## Upload

From this folder, with the key whose address is `g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd`:

```bash
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/troll" \
  -pkgdir "." \
  -gas-fee 10000000ugnot \
  -gas-wanted 80000000 \
  -broadcast \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  YOURKEY
```

Do not put another package in this folder. One folder, one package name.
