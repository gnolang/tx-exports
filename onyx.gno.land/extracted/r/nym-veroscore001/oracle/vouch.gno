package oracle

import (
	"chain"
	"errors"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Vouches let people who already score well bring others in. A proven wallet that is not
// an agent and has a base person score (facts and username, no vouches) of 50 or more may
// vouch for up to 3 wallets; a wallet keeps at most 8 vouchers. At read time each voucher
// that still has a base of 50 or more and is not an agent adds 5 points, at most 15. The
// base never includes vouches, so vouches cannot feed each other in a loop. A vouch taken
// back keeps its place for 30 days: scores are read live, so a place that freed at once
// would let the same vouchers lift one wallet after another past a one-time gate (a poll,
// an airdrop claim), each passing once before the vouches move on.
const (
	maxVouchesOut = 3                  // wallets one voucher vouches for
	maxVouchers   = 8                  // vouchers one wallet keeps
	vouchWait     = 30 * 24 * 60 * 60 // seconds a vouch taken back keeps its place
)

var (
	errVouchSelf    = errors.New("a wallet cannot vouch for itself")
	errVouchAgent   = errors.New("agents cannot vouch or be vouched for")
	errVouchFacts   = errors.New("only a wallet with proven facts can vouch: bring yours on chain first")
	errVouchBase    = errors.New("vouching needs a person score of 50 or more from facts and username")
	errVouchTwice   = errors.New("you already vouch for this wallet")
	errVouchesOut   = errors.New("a wallet can vouch for at most 3 wallets: unvouch one first")
	errVouchersFull = errors.New("this wallet already has 8 vouchers that count")
	errNoVouch      = errors.New("you do not vouch for this wallet")
	errVouchWait    = errors.New("a vouch taken back keeps its place for 30 days: no place is free yet")
)

var (
	vouchesOut = avl.NewTree() // voucher -> []address it vouches for, oldest first
	vouchesIn  = avl.NewTree() // wallet -> []address of its vouchers, oldest first
	vouchWaits = avl.NewTree() // voucher -> []int64: when each place it took back frees, Unix seconds
)

// Vouch puts the caller's name behind another wallet. A full list of 8 vouchers makes room
// only by dropping one that no longer counts.
func Vouch(cur realm, target address) {
	from := cur.Previous().Address()
	switch {
	case !isCanonical(target):
		panic(errAddress)
	case target == from:
		panic(errVouchSelf)
	case isAgent(from) || isAgent(target):
		panic(errVouchAgent)
	case storedFacts(from) == nil:
		panic(errVouchFacts)
	case basePerson(from) < minVoucherBase:
		panic(errVouchBase)
	}
	out := listOf(vouchesOut, from)
	if hasAddr(out, target) {
		panic(errVouchTwice)
	}
	if len(out) >= maxVouchesOut {
		panic(errVouchesOut)
	}
	if len(out)+len(waitsOf(from, time.Now().Unix())) >= maxVouchesOut {
		panic(errVouchWait)
	}
	in := listOf(vouchesIn, target)
	if len(in) >= maxVouchers {
		i := firstNotCounting(in)
		if i < 0 {
			panic(errVouchersFull)
		}
		dropped := in[i]
		in = withoutAddr(in, dropped)
		setList(vouchesOut, dropped, withoutAddr(listOf(vouchesOut, dropped), target))
		chain.Emit("VouchDropped", "from", dropped.String(), "to", target.String())
	}
	setList(vouchesIn, target, withAddr(in, from))
	setList(vouchesOut, from, withAddr(out, target))
	chain.Emit("Vouched", "from", from.String(), "to", target.String())
}

// Unvouch takes the caller's vouch back. It always works, whatever the caller's score; the
// place it frees can be used again 30 days later.
func Unvouch(cur realm, target address) {
	from := cur.Previous().Address()
	out := listOf(vouchesOut, from)
	if !hasAddr(out, target) {
		panic(errNoVouch)
	}
	now := time.Now().Unix()
	vouchWaits.Set(from.String(), append(waitsOf(from, now), now+vouchWait))
	setList(vouchesOut, from, withoutAddr(out, target))
	setList(vouchesIn, target, withoutAddr(listOf(vouchesIn, target), from))
	chain.Emit("Unvouched", "from", from.String(), "to", target.String())
}

// Vouchers lists who vouches for a wallet, oldest first (at most 8), counting or not.
func Vouchers(addr address) []address {
	return withoutAddr(listOf(vouchesIn, addr), "")
}

// VouchesBy lists the wallets a voucher vouches for, oldest first (at most 3).
func VouchesBy(addr address) []address {
	return withoutAddr(listOf(vouchesOut, addr), "")
}

// VouchWaits lists when each place a voucher took back frees again, in Unix seconds, for
// those still waiting (at most 3). A wallet may vouch again while VouchesBy and VouchWaits
// hold fewer than 3 between them.
func VouchWaits(addr address) []int64 {
	return waitsOf(addr, time.Now().Unix())
}

// basePerson is the person score without vouches: proven facts and username, or the
// username alone for a wallet without proven facts. An agent's is 0.
func basePerson(addr address) int {
	if isAgent(addr) {
		return 0
	}
	if f := storedFacts(addr); f != nil {
		return personScore(addr, f)
	}
	return nameScore(addr)
}

// counts tells whether a voucher's vouch adds points right now.
func counts(voucher address) bool {
	return basePerson(voucher) >= minVoucherBase // 0 for an agent
}

// vouchPoints is 5 for each voucher that still counts, at most 15. An agent gets none.
func vouchPoints(addr address) int {
	if isAgent(addr) {
		return 0
	}
	n := 0
	for _, from := range listOf(vouchesIn, addr) {
		if counts(from) {
			n += vouchWorth
			if n >= maxVouchPoints {
				return maxVouchPoints
			}
		}
	}
	return n
}

// personTotal is the person score: base plus vouch points, at most 100; 0 for an agent.
// base is the wallet's base person score, from stored facts or from a leaf being checked.
func personTotal(addr address, base int) int {
	if isAgent(addr) {
		return 0
	}
	return atMost(base+vouchPoints(addr), 100)
}

// waitsOf is when each place the voucher took back frees, for those still waiting: at most
// 3, as a voucher has 3 places. Always a new slice.
func waitsOf(voucher address, now int64) []int64 {
	v := vouchWaits.Get(voucher.String())
	if v == nil {
		return nil
	}
	out := []int64{}
	for _, t := range v.([]int64) {
		if t > now {
			out = append(out, t)
		}
	}
	return out
}

func firstNotCounting(l []address) int {
	for i, a := range l {
		if !counts(a) {
			return i
		}
	}
	return -1
}

// Lists of addresses are short (at most 16) and always replaced whole, never changed in
// place, so a slice read from a tree is never aliased by a later write.

func listOf(t *avl.Tree, addr address) []address {
	v := t.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.([]address)
}

func setList(t *avl.Tree, addr address, l []address) {
	if len(l) == 0 {
		t.Remove(addr.String())
		return
	}
	t.Set(addr.String(), l)
}

func hasAddr(l []address, a address) bool {
	for _, x := range l {
		if x == a {
			return true
		}
	}
	return false
}

func withAddr(l []address, a address) []address {
	out := make([]address, 0, len(l)+1)
	out = append(out, l...)
	return append(out, a)
}

func withoutAddr(l []address, a address) []address {
	out := make([]address, 0, len(l))
	for _, x := range l {
		if x != a {
			out = append(out, x)
		}
	}
	return out
}
