// Package launchpad is a token launchpad. Anyone can launch a GRC20 token that
// trades against a bonding curve. When the curve sells out, the raised GNOT and
// the reserved tokens become a constant-product pool inside this realm, and
// that liquidity can never be withdrawn.
//
// # Trust model
//
//   - Nobody can mint. The full supply is minted once, at launch, to this
//     realm. There is no creator allocation.
//   - Nobody can withdraw user funds or pool liquidity. There is no function
//     that does it.
//   - The creator earns the curve trading fee and can only claim that.
//   - The deployer address (the treasury) can only collect the creation fees.
//
// # Funds
//
// GNOT is only accepted from a direct user call, because the amount is read
// from the transaction's attached coins. See depositNative.
//
// Time is unix seconds from the block time.
package launchpad

import (
	"strconv"
	"time"

	"chain/runtime/unsafe"

	"gno.land/p/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/curve"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
)

// basePath is this realm's path, used for links in Render.
const basePath = "/r/g1fkcy9pckkc4txlc85qe0w3zwzsmu0p4h8rtlf8/launchpad"

const (
	denom    = "ugnot"
	decimals = 6

	// creationFee is paid to the treasury on every launch. It makes mass
	// spam launches cost real money.
	creationFee int64 = 1_000_000 // 1 GNOT
	// minTrade is the smallest gross GNOT amount for a buy.
	minTrade uint64 = 10_000 // 0.01 GNOT

	// Early window: while a token has had fewer than earlyTrades trades, one
	// address can buy at most earlyCapBps of the curve tokens in total.
	earlyTrades = 20
	earlyCapBps = 200 // 2%

	maxNameLen   = 32
	minSymbolLen = 2
	maxSymbolLen = 10
	maxDescLen   = 280

	recentTrades = 20
)

type phase uint8

const (
	phaseCurve phase = iota
	phaseAMM
)

func (p phase) String() string {
	if p == phaseAMM {
		return "GRADUATED"
	}
	return "CURVE"
}

type tradeRec struct {
	buy    bool
	who    address
	tokens uint64
	quote  uint64 // gross GNOT paid in, or net GNOT paid out
	at     int64
}

type tokenRec struct {
	id          int
	symbol      string
	name        string
	description string
	creator     address
	createdAt   int64
	key         string // grc20reg key

	token  *grc20.Token
	ledger *grc20.PrivateLedger

	phase       phase
	curve       *curve.Curve
	pool        *curve.Pool // nil until graduation
	graduatedAt int64

	creatorFees uint64    // earned and not yet claimed
	trades      int       // trades so far
	early       *avl.Tree // address -> uint64 bought in the early window, nil after
	volume      uint64    // gross GNOT volume
	recent      []tradeRec
}

var (
	byID     = avl.NewTree() // padded id -> *tokenRec
	bySymbol = avl.NewTree() // symbol -> *tokenRec
	idSeq    int

	graduated = avl.NewTree() // padded graduation order -> *tokenRec
	gradSeq   int

	nextTokenID seqid.ID

	// params is the shape every launch uses.
	params = curve.DefaultParams()

	// treasury can only collect protocolFees (the creation fees).
	treasury     = unsafe.OriginCaller()
	protocolFees uint64
)

func idKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func now() int64 { return time.Now().Unix() }

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func mustToken(symbol string) *tokenRec {
	v := bySymbol.Get(symbol)
	if v == nil {
		panic("launchpad: unknown token")
	}
	return v.(*tokenRec)
}

// toInt converts an amount to int64, which is what coins and GRC20 use.
func toInt(n uint64) int64 {
	if n > 1<<63-1 {
		panic("launchpad: amount overflow")
	}
	return int64(n)
}

// reserve is the GNOT this token's trading reserves hold, in ugnot.
func (r *tokenRec) reserve() uint64 {
	if r.phase == phaseAMM {
		return r.pool.Quote()
	}
	return r.curve.RealQuote()
}

func (r *tokenRec) price(scale uint64) uint64 {
	if r.phase == phaseAMM {
		return r.pool.SpotPrice(scale)
	}
	return r.curve.SpotPrice(scale)
}

func (r *tokenRec) addTrade(t tradeRec) {
	r.recent = append(r.recent, t)
	if len(r.recent) > recentTrades {
		r.recent = r.recent[len(r.recent)-recentTrades:]
	}
	r.volume += t.quote
}
