package oracle

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/council/v1"
)

type sample struct {
	price  int64
	height int64
	set    bool
}

type poster struct {
	addr    address
	s       sample
	addedAt int64 // 0 for the launch posters
}

var (
	posters []poster

	// The published price. It follows the posters' middle value at no more
	// than speedLimitBps an hour, so stolen keys cannot jump it in one step.
	refPrice  int64
	refHeight int64
	refSet    bool

	speedLimitBps int64
	board         *council.Council

	lastOkHeight int64 // last post after which a price was available
	failSince    int64 // first post after lastOkHeight that gave no price, or 0
)

func init() {
	reset([]address{poster1, poster2, poster3},
		[]address{signerAddress(CouncilSigner1), signerAddress(CouncilSigner2), signerAddress(CouncilSigner3)})
}

func reset(ps []address, signers []address) {
	posters = nil
	for _, p := range ps {
		posters = append(posters, poster{addr: p})
	}
	refPrice, refHeight, refSet = 0, 0, false
	lastOkHeight, failSince = 0, 0
	speedLimitBps = DefaultSpeedLimitBps
	board = council.New(signers, CouncilThreshold, ProposalExpiryBlocks)
}

func posterIndex(who address) int {
	for i, p := range posters {
		if p.addr == who {
			return i
		}
	}
	return -1
}

func Submit(cur realm, symbol string, price int64) {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}
	if len(unsafe.OriginSend()) != 0 {
		panic(ErrBadSend)
	}
	who := cur.Previous().Address()
	index := posterIndex(who)
	if index < 0 {
		panic(ErrNotAttester)
	}
	if symbol != Symbol {
		panic(ErrBadSymbol)
	}
	if price < MinPrice || price > MaxPrice {
		panic(ErrBadPrice)
	}
	height := runtime.ChainHeight()
	if height <= 0 {
		panic(ErrBadHeight)
	}
	posters[index].s = sample{price, height, true}
	chain.Emit("oracle_submit", "attester", string(who), "symbol", symbol,
		"price", strconv.FormatInt(price, 10), "height", strconv.FormatInt(height, 10))
	updateRef(height)
}

// publish returns the published price at height: the posters' middle value,
// reached by moving from the last published price by at most the speed limit
// for the time since then. That time counts at most one freshness window, so
// a long outage earns no extra allowance. It changes nothing.
func publish(height int64) (int64, bool) {
	target, _, ok := middle(height)
	if !ok {
		return 0, false
	}
	if !refSet || speedLimitBps == 0 {
		return target, true
	}
	elapsed := height - refHeight
	if elapsed < 0 {
		elapsed = 0
	}
	if elapsed > MaxAgeBlocks {
		elapsed = MaxAgeBlocks
	}
	// refPrice <= 1e12 and speed <= 2500: the product stays far below 2^63.
	maxMove := refPrice * speedLimitBps / 10000 * elapsed / BlocksPerHour
	next := target
	if target > refPrice+maxMove {
		next = refPrice + maxMove
	} else if target < refPrice-maxMove {
		next = refPrice - maxMove
	}
	if next < MinPrice {
		next = MinPrice
	}
	return next, true
}

// updateRef stores the published price after a post.
func updateRef(height int64) {
	next, ok := publish(height)
	if !ok {
		if refSet && failSince == 0 {
			failSince = height
		}
		return
	}
	lastOkHeight, failSince = height, 0
	if target, _, _ := middle(height); next != target {
		chain.Emit("price_limited", "target", strconv.FormatInt(target, 10), "published", strconv.FormatInt(next, 10))
	}
	refPrice, refHeight, refSet = next, height, true
}

// pairAgrees reports whether hi is within MaxPairSpreadBps of lo (lo <= hi).
func pairAgrees(lo, hi int64) bool {
	return (hi-lo)*10000 <= lo*MaxPairSpreadBps
}

func fresh(s sample, height int64) bool {
	return s.set && s.price >= MinPrice && s.price <= MaxPrice && s.height > 0 &&
		height >= s.height && height-s.height <= MaxAgeBlocks
}

// middle returns the posters' middle value at height: the median of an odd
// number of fresh samples, or the midpoint of the two middle ones, which must
// agree within 5% (otherwise one bad poster could move the price halfway).
func middle(height int64) (int64, int, bool) {
	var prices [MaxPosters]int64
	n := 0
	for _, p := range posters {
		if fresh(p.s, height) {
			prices[n] = p.s.price
			n++
		}
	}
	if n < 2 {
		return 0, n, false
	}
	for i := 1; i < n; i++ {
		for j := i; j > 0 && prices[j] < prices[j-1]; j-- {
			prices[j], prices[j-1] = prices[j-1], prices[j]
		}
	}
	if n%2 == 1 {
		return prices[n/2], n, true
	}
	lo, hi := prices[n/2-1], prices[n/2]
	if !pairAgrees(lo, hi) {
		return 0, n, false
	}
	return lo + (hi-lo)/2, n, true
}

// GetPrice returns the published price while enough fresh posters agree.
func GetPrice(symbol string) (price int64, attestersCounted int, ok bool) {
	if symbol != Symbol {
		return 0, 0, false
	}
	height := runtime.ChainHeight()
	_, n, _ := middle(height)
	p, ok := publish(height)
	if !ok || !refSet {
		return 0, n, false
	}
	return p, n, true
}

// TargetPrice is the posters' middle value before the speed limit.
func TargetPrice() (int64, bool) {
	p, _, ok := middle(runtime.ChainHeight())
	return p, ok
}

// UnavailableSince returns the height from which there has been no price, or 0
// while a price is available or if there has never been one. It is the
// earliest event after the last good post that could have ended the price: a
// post that gave none, or a sample going stale. Taking the earliest keeps any
// hold that depends on it as short as possible.
func UnavailableSince() int64 {
	height := runtime.ChainHeight()
	if _, _, ok := GetPrice(Symbol); ok || !refSet {
		return 0
	}
	since := failSince
	for _, p := range posters {
		if !p.s.set {
			continue
		}
		expiry := p.s.height + MaxAgeBlocks + 1
		if expiry > lastOkHeight && expiry <= height && (since == 0 || expiry < since) {
			since = expiry
		}
	}
	if since == 0 {
		return lastOkHeight + 1
	}
	return since
}

// Return scalar copies; no pointer or mutable container leaves the realm.
func GetAttestation(who address) (price int64, height int64, set bool) {
	index := posterIndex(who)
	if index < 0 {
		return 0, 0, false
	}
	s := posters[index].s
	return s.price, s.height, s.set
}

func Posters() []address {
	out := make([]address, len(posters))
	for i, p := range posters {
		out[i] = p.addr
	}
	return out
}

func SpeedLimit() int64 { return speedLimitBps }

func Render(_ string) string {
	price, count, ok := GetPrice(Symbol)
	target, _ := TargetPrice()
	out := "# Imara oracle\n\nTeam-operated posters: " + strconv.Itoa(len(posters)) +
		". At least 2 fresh posts; the two middle posts must agree within 5%. Freshness: 900 blocks. Speed limit: " +
		strconv.FormatInt(speedLimitBps, 10) + " bps an hour.\n\nPublished price (8 decimals): " + strconv.FormatInt(price, 10) +
		"; posters' middle value: " + strconv.FormatInt(target, 10) + "; fresh posters: " + strconv.Itoa(count) +
		"; available: " + strconv.FormatBool(ok) + ".\n\nCouncil: " + strconv.Itoa(board.Threshold()) + " of " +
		strconv.Itoa(len(board.Signers())) + " team keys may remove a poster at once and add one after a 48-hour wait. Unaudited. No admin price setter."
	return out
}
