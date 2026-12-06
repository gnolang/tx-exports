# harberger

A market of lots held under a **Harberger tax**, as a Gno package any realm can import.

Each holder names their lot's price and pays tax on that price every period, from a deposit they prepay. Anyone can buy a held lot at its price at any time. The tax, and the fee for claiming an empty lot, are shared equally among everyone holding a lot.

It is the money engine of [Tavern Deeds](https://github.com/galaxygaming9999-hub/tavern-deeds), extracted so other realms can use it for land, billboards, names, seats or anything scarce that should go to whoever values it most.

```go
import "gno.land/p/g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h/harberger/v0"

var market = harberger.New(harberger.DefaultConfig(), 144)

func Buy(cur realm, lot int, newPrice int64) {
	caller := runtime.PreviousRealm().Address()
	sent := banker.OriginSend().AmountOf("ugnot")
	out, err := market.Buy(caller, lot, newPrice, sent, runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	pay(out) // send each harberger.Transfer with a banker
}
```

## What it does

- **Buy** claims an empty lot for the claim fee, or buys a held lot at its price. Anything sent above the cost becomes the deposit. The seller gets the price plus what is left of their deposit.
- **SetPrice**, **TopUp**, **Withdraw** and **Abandon** are the holder's controls.
- **Claim** pays out a holder's dividends.
- **Settle** charges every lot its tax up to a block and forecloses lots whose deposit ran out. Every action settles first, so no keeper bot is needed.
- **OnChange** is called whenever a lot changes holder, with the reason: claimed, bought, abandoned or foreclosed.
- **Owes** is everything the market is liable for. The realm holding its coins should always hold exactly that much.

The market moves no coins itself. Each action takes the caller, the coins sent and the block height, and returns the payouts to make, so the realm stays in charge of its banker and tests run without a chain.

Dividends use a running "dividend per lot" counter, so paying every holder is one addition, not a loop over holders.

## Rules

`Config` sets the tax rate (basis points per period), the period length in blocks, the price range, the claim fee and how many periods of tax a new holder must prepay. `DefaultConfig` is what Tavern Deeds uses: 2% per 23,400 blocks (about a day on Onyx), prices from 1 to 100,000 GNOT, a 1 GNOT claim fee and one period prepaid.

## Tests

- 11 tests, including 300 mixed actions that check after every step that the coins in, minus the coins out, equal what the market owes.
- In the Tavern Deeds repository, a parity test runs 400 actions through this package and through the live realm's own engine and checks they agree lot by lot, coin by coin.
