// Package markets is Evenhand's reference prediction-market realm.
package markets

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/jury/v1"
	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/pmamm/v1"
	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/shares/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	FeeBps         int64 = 100
	MinFunding     int64 = 1_000_000
	ObserverReward int64 = 100_000
	MinWindow      int64 = 60
	MaxWindow      int64 = 30 * 86400
	MinLiquidity         = 100.0
	HistoryCap           = 64
	MaxHolders           = 256

	KindFact = 1
	KindJury = 2

	FactUsersAtLeast   = 1
	FactHeightAtLeast  = 2
	FactBalanceAtLeast = 3
	FactMarketYes      = 4
)

type factTerms struct {
	kind      int
	target    string
	threshold int64
}

type juryTerms struct {
	propose, challenge, commit, reveal int64
	quorum                             int
	bond                               int64
}

type pricePoint struct {
	at, bps int64
}

type market struct {
	id                         uint64
	kind                       int
	question, rules, rulesHash string
	creator                    address
	opens, closes              int64
	fact                       factTerms
	jury                       juryTerms

	pool                                              pmamm.Pool
	initialLiquidity                                  float64
	ledger                                            *shares.Ledger
	observerReward, funding, fees, earnedFees, volume int64
	releasedYes, releasedNo                           int64
	history                                           []pricePoint
	historyStart                                      int
	demo                                              bool

	proposer, disputer address
	proposed, result   int
	reason             string
	challengeEnd       int64
	caseID             uint64
}

var markets avl.Tree
var marketCount uint64
var settledCount uint64

func key(id uint64) string { return strconv.FormatUint(id, 10) }

func find(id uint64) *market {
	m, _ := markets.Get(key(id)).(*market)
	return m
}

func get(id uint64) *market {
	m := find(id)
	if m == nil {
		panic("market not found")
	}
	return m
}

func received(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payment requires a direct call")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount <= 0 ||
		coins[0].Amount > pmamm.MaxAmount+ObserverReward {
		panic("expected a bounded ugnot payment")
	}
	return coins[0].Amount
}

func requireNoPayment(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic("unexpected payment")
	}
}

func send(cur realm, to address, amount int64) {
	if amount > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
	}
}

func validText(text string, maxBytes int) bool {
	return utf8.ValidString(text) && len(text) <= maxBytes && strings.TrimSpace(text) != ""
}

func CreateFactMarket(cur realm, question, rules string, fact int, target string, threshold, closeAt, p0Bps int64) uint64 {
	runtime.AssertOriginCall()
	funding := received(cur) - ObserverReward
	switch fact {
	case FactUsersAtLeast, FactHeightAtLeast:
		if target != "" || threshold <= 0 {
			panic("expected a positive threshold and an empty target")
		}
	case FactBalanceAtLeast:
		if !address(target).IsValid() || threshold <= 0 {
			panic("expected a valid address and a positive threshold")
		}
	case FactMarketYes:
		id, err := strconv.ParseUint(target, 10, 64)
		if err != nil || id == 0 || id > marketCount || threshold != 0 {
			panic("target must be an earlier market and threshold must be zero")
		}
	default:
		panic("unsupported fact")
	}
	m := &market{
		kind: KindFact, fact: factTerms{fact, target, threshold}, observerReward: ObserverReward,
	}
	return create(m, cur.Previous().Address(), question, rules, funding, closeAt, p0Bps)
}

func CreateJuryMarket(cur realm, question, rules string, closeAt, p0Bps, proposeSecs, challengeSecs, commitSecs, revealSecs int64, quorum int, bond int64) uint64 {
	runtime.AssertOriginCall()
	funding := received(cur)
	for _, window := range []int64{proposeSecs, challengeSecs, commitSecs, revealSecs} {
		if window < MinWindow || window > MaxWindow {
			panic("invalid jury window")
		}
	}
	if quorum < 2 || quorum > jury.MaxJurors || bond <= 0 || bond > pmamm.MaxAmount {
		panic("invalid quorum or bond")
	}
	m := &market{
		kind: KindJury, jury: juryTerms{proposeSecs, challengeSecs, commitSecs, revealSecs, quorum, bond},
	}
	return create(m, cur.Previous().Address(), question, rules, funding, closeAt, p0Bps)
}

func create(m *market, creator address, question, rules string, funding, closes, p0Bps int64) uint64 {
	now := time.Now().Unix()
	if closes < now+MinWindow || closes > now+MaxWindow || funding < MinFunding ||
		!validText(question, 240) || !validText(rules, 2048) {
		panic("invalid funding, close time, question or rules")
	}
	pool, yes, no := pmamm.NewPool(funding, p0Bps)
	m.id = marketCount + 1
	m.creator, m.funding = creator, funding
	m.question, m.rules, m.opens, m.closes = question, rules, now, closes
	m.pool, m.initialLiquidity = pool, pool.L
	m.ledger = shares.NewLedger()
	m.ledger.MintSets(funding)
	m.ledger.Credit(creator, shares.Yes, yes)
	m.ledger.Credit(creator, shares.No, no)
	m.demo = strings.HasPrefix(question, "[DEMO] ")
	m.rulesHash = hashTerms(m, p0Bps)
	m.recordPrice(now)
	m.checkConservation()
	markets.Set(key(m.id), m)
	marketCount = m.id
	return m.id
}

func hashTerms(m *market, startPrice int64) string {
	j := m.jury
	f := m.fact
	values := []string{"evenhand/market/1", m.question, m.rules, string(m.creator), f.target}
	for _, n := range []int64{int64(m.kind), m.opens, m.closes, startPrice, m.funding, int64(f.kind),
		f.threshold, j.propose, j.challenge, j.commit, j.reveal, int64(j.quorum), j.bond} {
		values = append(values, strconv.FormatInt(n, 10))
	}
	var encoded strings.Builder
	for _, value := range values {
		encoded.WriteString(strconv.Itoa(len(value)))
		encoded.WriteByte(':')
		encoded.WriteString(value)
	}
	hash := sha256.Sum256([]byte(encoded.String()))
	return hex.EncodeToString(hash[:])
}

func (m *market) checkConservation() {
	if !m.ledger.Conserved(m.pool.X, m.pool.Y) {
		panic("complete sets are not conserved")
	}
}

func (m *market) recordPrice(now int64) {
	point := pricePoint{now, pmamm.PriceYesBps(m.pool.X, m.pool.Y, m.pool.L)}
	if len(m.history) < HistoryCap {
		m.history = append(m.history, point)
		return
	}
	m.history[m.historyStart] = point
	m.historyStart = (m.historyStart + 1) % HistoryCap
}

func Probability(id uint64) int64 {
	m := find(id)
	if m == nil {
		return 0
	}
	switch m.result {
	case shares.ResYes:
		return 10_000
	case shares.ResNo:
		return 0
	case shares.ResInvalid:
		return 5_000
	}
	return pmamm.PriceYesBps(m.pool.X, m.pool.Y, m.pool.L)
}

func Position(id uint64, a address) (int64, int64) { return get(id).ledger.Balance(a) }
