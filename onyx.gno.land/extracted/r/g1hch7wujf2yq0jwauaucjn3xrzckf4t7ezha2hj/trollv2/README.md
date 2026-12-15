# troll

A coin is a user. The user is a coin.

Each address mints one coin. That coin is their page: a name, a ticker, and a picture. The creator can replace that picture, or add text under it. Other people can read the page, buy the coin, and leave a short note.

Realm: `gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/trollv2`

On Onyx, after it is uploaded: https://onyx.testnets.gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/trollv2

The picture page is not this folder. From the folder above this one, run `python3 serve.py` and open http://127.0.0.1:8787/ . The page writes the `gnokey` command. You paste it. The page does not spend for you.

## Mint

One address, one coin. A second mint from the same address is refused.

- The name can be up to 16 characters. Names may repeat.
- The ticker is 2 to 6 letters or digits. Tickers cannot repeat.
- The picture is plain text, up to 4000 characters, 80 characters on a line.

A full mint sends 11 gnot the first time. You receive 100 of your own coin. The value left after those 100 is split across the coins minted just before yours, at most eight of them. The split is even in value, so equal prices give equal amounts, as close as whole coins allow. If the most expensive coin costs more than its share, it is left out and the value is split again across the rest. If none of them fit, you receive 200 of your own.

A small mint sends less and receives 7 of your own coin only. The page shows the amount the realm is asking for. Later mints cost more as the pool follows its growth line. Pay the amount in the command, not an old number from this file.

Each mint also registers the coin as a GRC20. The path is `gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/trollv2.TICKER`. Another realm, including GnoSwap, can transfer that coin. Opening a pool there is a separate step and costs 100 GNS. Coins sent straight to this realm do not join the pool.

## The pool

Selling a coin back pays its redeem value: the shared baseline, plus whatever that ticker has earned above it. Buying from the pool costs more than that redeem value. The gap is the spread.

A standing buy or sell is only allowed in steps of 0.1 gnot. The realm fills the cheapest side first, whether that is another person's order or the pool.

## Notes

Only the owner can change a coin's page. Anyone who has minted can write on the common board. That costs one of their own coin, and the coin is burned. Their ticker is attached. Starting the text with `coin:CAT` files it under that coin as well. The match ignores case.

## Upload

From this folder, with the key whose address is `g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj`:

```bash
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/trollv2" \
  -pkgdir "." \
  -gas-fee 10000000ugnot \
  -gas-wanted 80000000 \
  -broadcast \
  -chainid onyx-1 \
  -remote https://onyx.rpc.onbloc.xyz \
  YOURKEY
```

Do not put another package in this folder. One folder, one package name.
