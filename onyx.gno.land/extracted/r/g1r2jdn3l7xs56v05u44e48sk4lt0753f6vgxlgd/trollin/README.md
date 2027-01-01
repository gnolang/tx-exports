# trollin

A coin is a user. One address mints one coin, and that coin is their page.

Realm: `gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/trollin`

This folder is the realm only. The page that draws it is not in here.

## Mint

The ticker is 2 to 6 letters or digits, and it cannot be reused. The first chapter is the text passed to the mint. The minter can keep editing it. No one else can.

`Setup` is a full mint. `Join` is a small one.

The first full mint costs 11 gnot and opens the barrel. The minter receives 200 of the new coin.

A later full mint costs the redeem of the coins it issues, plus 1 gnot. The minter receives 100 of their own coin. The rest of the payment buys from the coins minted just before theirs, at most eight. If one of those is too expensive for an even share, it is left out and the share is split again. If none of them fit, the minter receives 200 of their own and buys none.

A small mint costs 1 gnot. It pays the fee and issues no coins.

Each coin is registered as a GRC20:

`gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/trollin.TICKER`

Another realm can transfer that coin. Coins sent back here do not join the barrel. Selling them does.

## The barrel

There is one pool, and no order book.

`Buy` sends gnot and takes whole coins out of the pool. Gnot that does not buy one more whole coin is returned.

`Sell` returns coins to the pool. The pool pays that coin's floor: the redeem shared by every coin, plus whatever that ticker has earned above it. A sale does not lower the floor of the coins that remain.

Below the growth line, a buy pays 5% of the premium into the barrel. On the line or above it, 1%. The rate is chosen before the buy. If the floor runs more than 20% above the line, that fee is saved until the next epoch and poured in then. Each epoch draws a new line, 20% above the floor as it actually is. The first three epochs are a day, the next three a week, and after that a year. Missed time does not stack.

A buy can also wait one block. `CommitBuy` locks the gnot and a hash of the ticker. `RevealBuy` names the coin on a later block. If the price per coin is more than 5% above the committed ceiling, the gnot is returned. `CancelBuy` returns it anyway. One slow buy at a time.

## The page

`EditArt` changes a chapter. The first chapter belongs to the minter. A later chapter can be edited by the person who wrote it, until it is saved.

`WriteChapter`, `PinChapter`, and `DropChapter` each burn 10 of that coin, and each one refuses a caller who has not minted. The minter pays the same 10 for any chapter after the first.

`PinChapter` freezes a chapter and records the ticker that saved it. The first chapter cannot be frozen.

`DropChapter` does not erase the chapter. It leaves one line: who wrote it, and who removed it. A saved chapter cannot be removed. The first chapter cannot be removed. A removed chapter still counts toward the 2100.

`Say` burns 1 of the caller's own coin and posts on the common board. Starting the text with `coin:TICKER` also files it under that coin.

`Burn` destroys coins the caller holds. The last coin of a ticker still out cannot be burned. What is burned stays with the coins that remain: the shared floor rises for every coin, and that ticker's extra stays with its own coins.

`Transfer`, `Approve`, and `TransferFrom` move coins between addresses. `Send` moves coins from one coin's minter to another coin's minter.

## Upload

From this folder, with the key for `g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd`:

```bash
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1r2jdn3l7xs56v05u44e48sk4lt0753f6vgxlgd/trollin" \
  -pkgdir "." \
  -gas-fee 10000000ugnot \
  -gas-wanted 80000000 \
  -broadcast \
  -chainid onyx-1 \
  -remote https://onyx.rpc.onbloc.xyz \
  YOURKEY
```

Change the chain id and the remote when you are not on Onyx. Do not put another package in this folder.
