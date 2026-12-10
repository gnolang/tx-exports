package lastcall

// Every tunable number of the market lives in this file.

const (
	// microPerALE converts ALE prices to the integer micro-ALE we store.
	microPerALE = 1_000_000
	// s0Micro is the opening price of ALE: 100.00.
	s0Micro int64 = 100 * microPerALE

	// sigma is the true volatility of ALE per tick. The price process uses
	// exactly this value, so Black-Scholes at sigma is the fair price.
	sigma = 0.02
	// volSpread widens the house quotes: ask at sigma·(1+volSpread), bid at
	// sigma·(1−volSpread).
	volSpread = 0.10
	// minEdge (in points) is added to the ask and removed from the bid.
	minEdge = 0.01

	// tickBlocks is the number of blocks between two bells (~5 min on Onyx).
	tickBlocks int64 = 80
	// pointValue is the ugnot value of one point of payout.
	pointValue int64 = 50_000
	// widthPct sets the spread width and the strike step: 5% of spot.
	widthPct = 0.05

	// shortExpiry and longExpiry are how far ahead series expire (in ticks);
	// shortEvery and longEvery are how often new ones are listed.
	shortExpiry int64 = 12
	shortEvery  int64 = 3
	longExpiry  int64 = 36
	longEvery   int64 = 12
	// firstExpiry is the extra short expiry listed at deploy so the first
	// settlement happens quickly.
	firstExpiry int64 = 3

	// maxQtyPerTx caps the size of one Buy or Sell.
	maxQtyPerTx int64 = 50

	// haltAfterTicksMissed is how many missed bells halt the market and let
	// anyone call Abandon. 72 ticks is ~6 hours: generous on purpose, so a
	// late scheduled keeper never triggers refunds by accident.
	haltAfterTicksMissed int64 = 72

	// volWindow is how many bells the realized volatility looks back.
	volWindow int64 = 48

	// blockSeconds is the approximate block time, for display only.
	blockSeconds = 3.7

	// denom is the only coin the market accepts.
	denom = "ugnot"
)

// anchor is r0 = sha256^N(seed) of the barkeep's hash chain. Each tick must
// reveal the next preimage. This value is the public demo chain
// (seed = sha256("demo-seed")) and is replaced by the production anchor at
// deploy time.
const anchor = "2c451bfb4102606d1cbca9b71c0cbf410e0f53b32e5b428fa40a954cdc0490b2"

// adminAddr and keeperAddr are replaced by the real keys at deploy time.
// They may not trade, a courtesy rule only: see the threat model.
// botAddr is Barnaby, the labeled demo bot, excluded from user numbers.
const (
	adminAddr  address = "g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j"
	keeperAddr address = "g1xju95dm48k9yzuh993j4jnqz4n8ksnr2459qnr"
	botAddr    address = "g1xlc07hqt7hxh2mcdkcv6023z22fgh4xka3rcks"
)
