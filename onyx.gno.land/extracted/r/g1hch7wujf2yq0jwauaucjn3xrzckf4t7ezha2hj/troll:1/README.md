# troll

A coin is a user. The user is a coin.

Each address mints one coin. That coin is their page: a name, a ticker, a picture, and a skin. Other people can read the page, buy the coin, and leave a short note.

Realm: `gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/troll`

On Onyx, after it is uploaded: https://onyx.testnets.gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/troll

The picture page is not this folder. From the folder above this one, run `python3 serve.py` and open http://127.0.0.1:8787/ . The page writes the `gnokey` command. You paste it. The page does not spend for you.

## Mint

One address, one coin. A second mint from the same address is refused.

- The name can be up to 16 characters. Names may repeat.
- The ticker is 2 to 6 letters or digits. Tickers cannot repeat.
- The picture is plain text, up to 4000 characters, 80 characters on a line.

A full mint sends 11 gnot the first time. You receive 100 of your own coin and up to 100 more, shared across at most eight coins minted just before yours. That is nine coins in all, counting yours. If a coin in that group is already too expensive to buy a whole one, it is left out. If none of them fit, you receive 200 of your own.

A small mint sends less and receives 7 of your own coin only. The page shows the amount the realm is asking for. Later mints cost more as the pool follows its growth line. Pay the amount in the command, not an old number from this file.

Anything you send above the price stays in the pool.

## The pool

Selling a coin back pays its redeem value: the shared baseline, plus whatever that ticker has earned above it. Buying from the pool costs more than that redeem value. The gap is the spread.

A standing buy or sell is only allowed in steps of 0.1 gnot. The realm fills the cheapest side first, whether that is another person's order or the pool.

## Notes and letters

The creator writes on their own page for free.

Someone else pays 1 of that coin to leave a public note. The coin goes to the creator.

A letter is encrypted in the browser. The realm stores the scrambled text and the creator's public key. It cannot read the letter. The key that opens it is not the key that spends gnot.

## Upload

From this folder, with the key whose address is `g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj`:

```bash
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1hch7wujf2yq0jwauaucjn3xrzckf4t7ezha2hj/troll" \
  -pkgdir "." \
  -gas-fee 10000000ugnot \
  -gas-wanted 80000000 \
  -broadcast \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  YOURKEY
```

Do not put another package in this folder. One folder, one package name.
