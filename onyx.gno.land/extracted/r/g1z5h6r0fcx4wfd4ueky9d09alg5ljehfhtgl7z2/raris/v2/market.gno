package raris

import "chain"

const (
	quoteLife       int64 = 900
	evidenceMaxLife int64 = 604_800
)

type quote struct {
	bid  int64
	ask  int64
	when int64
}

type report struct {
	publisher address
	cost      int64
	value     int64
	revision  int64
	expires   int64
	note      string
}

type strategy struct {
	swapToken string
	poolPath  string
	poolFee   string
	operator  address
	title     string
	yield     int64
	enabled   bool
	reserve   int64
	supply    int64
	quote     quote
	providers map[string]address
	reports   map[string]report
}

var strategyIDs []string
var strategies = make(map[string]*strategy)

func safeText(s string, max int) bool {
	if len(s) == 0 || len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == ' ' || c == '-' || c == '.' || c == ',') {
			return false
		}
	}
	return true
}

func validID(id string) bool {
	if len(id) == 0 || len(id) > 24 || id[0] < 'a' || id[0] > 'z' {
		return false
	}
	for i := 1; i < len(id); i++ {
		c := id[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

func getStrategy(id string) *strategy {
	s := strategies[id]
	if s == nil {
		panic("unknown strategy")
	}
	return s
}

func marketOperator(id string, who address) *strategy {
	s := getStrategy(id)
	if s.operator != who {
		panic("strategy operator required")
	}
	return s
}

// RegisterStrategy opens a quote market and deposits its initial redemption reserve.
func RegisterStrategy(cur realm, id, title string, yieldBPS int64) {
	who, amount := payment(cur)
	s := registerStrategy(who, id, title, yieldBPS)
	s.reserve = amount
	chain.Emit("StrategyRegistered", "strategy", id, "operator", string(who), "reserve", number(amount))
}

func registerStrategy(who address, id, title string, yieldBPS int64) *strategy {
	if !validID(id) || !safeText(title, 64) || yieldBPS < 0 || yieldBPS > 100_000 ||
		strategies[id] != nil {
		panic("invalid or unavailable strategy")
	}
	strategyIDs = append(strategyIDs, id)
	strategies[id] = &strategy{
		operator: who, title: title, yield: yieldBPS, enabled: true,
		providers: make(map[string]address), reports: make(map[string]report),
	}
	return strategies[id]
}

func FundStrategy(cur realm, id string) {
	_, amount := payment(cur)
	s := getStrategy(id)
	if s.swapToken != "" {
		panic("GnoSwap strategies use pool liquidity")
	}
	if amount > moneyMax-s.reserve {
		panic("strategy reserve limit")
	}
	s.reserve += amount
	chain.Emit("StrategyFunded", "strategy", id, "ugnot", number(amount))
}

func SetStrategyEnabled(cur realm, id string, enabled bool) {
	s := marketOperator(id, noCoins(cur))
	s.enabled = enabled
	if !enabled {
		s.quote = quote{}
	}
}

func PublishQuote(cur realm, id string, bid, ask int64) {
	s := marketOperator(id, noCoins(cur))
	if !s.enabled || s.swapToken != "" || bid <= 0 || bid > ask || ask > maxPrice {
		panic("invalid strategy quote")
	}
	s.quote = quote{bid, ask, now()}
	chain.Emit("QuotePublished", "strategy", id, "bid", number(bid), "ask", number(ask))
}

func currentQuote(s *strategy, at int64) bool {
	return s.enabled && s.quote.ask > 0 && at >= s.quote.when && at-s.quote.when <= quoteLife
}

func sourceKind(kind string) bool {
	return kind == "market" || kind == "risk" || kind == "liquidity" || kind == "diligence"
}

func SetProvider(cur realm, id, kind string, provider address) {
	s := marketOperator(id, noCoins(cur))
	if !sourceKind(kind) {
		panic("unknown evidence kind")
	}
	s.providers[kind] = provider
}

func PublishEvidence(cur realm, id, kind string, price, score, validFor int64, note string) {
	who := noCoins(cur)
	s := getStrategy(id)
	if !sourceKind(kind) || s.providers[kind] != who {
		panic("evidence publisher required")
	}
	if !validMoney(price) || score < 0 || score > 100 || validFor <= 0 ||
		validFor > evidenceMaxLife || !safeText(note, 120) {
		panic("invalid evidence")
	}
	revision := s.reports[kind].revision + 1
	s.reports[kind] = report{who, price, score, revision, now() + validFor, note}
	chain.Emit("EvidencePublished", "strategy", id, "kind", kind, "revision", number(revision), "ugnot", number(price))
}
