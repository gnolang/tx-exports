// Package rulepay is a conditional-payment vault realm.
//
// A user locks ugnot together with a rule: "pay <recipient> when the
// attested price of <symbol> crosses <threshold>", either once or as a
// repeating DCA drip (fixed amount every interval, while the price
// condition holds). An off-chain agent attests prices by posting them to
// the realm; the realm itself verifies the rule and moves the funds, so
// the agent can never move money outside a rule the owner created.
// Anyone may call Execute once a rule's condition holds (keeperless);
// the owner may cancel at any time and reclaim the unspent remainder.
//
// Prices are integer micro-USD (1 USD = 1_000_000). Amounts are ugnot.
//
// Trust model, stated plainly: the price oracle is a single attester
// address set by the realm admin. A dishonest attester can post a false
// price and trigger a rule early, but cannot redirect funds, change
// amounts, or touch rules whose condition the false price does not meet.
// Multi-attester median pricing is the roadmap item that removes this.
package rulepay

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Direction of the price condition.
const (
	DirAtOrBelow = -1 // execute when price <= threshold (buy-the-dip / DCA cap)
	DirAtOrAbove = 1  // execute when price >= threshold (take-profit style)
)

// maxPriceAgeSec bounds how stale an attested price may be at execution.
const maxPriceAgeSec = 900

type rule struct {
	id             int
	owner          address
	recipient      address
	symbol         string
	direction      int
	thresholdMicro int64
	amountPerExec  int64 // ugnot paid per execution
	remaining      int64 // ugnot still locked
	intervalSec    int64 // 0 = one-shot; >0 = DCA drip
	expiresUnix    int64
	lastExecUnix   int64
	execCount      int
	active         bool
}

type price struct {
	symbol       string
	priceMicro   int64
	observedUnix int64
	attester     address
}

type execution struct {
	ruleID     int
	recipient  address
	amount     int64
	priceMicro int64
	unix       int64
}

var (
	admin      address
	agent      address
	rules      []*rule
	prices     []*price // one entry per symbol, replaced in place
	executions []execution
)

// deployer is the realm admin and default price attester, as a literal.
// It must NOT be captured from the caller in init(): on Onyx (and mainnet)
// MsgAddPackage stores a package inert and package initialization runs
// inside the package approver's MsgEnablePackage transaction, so capturing
// the caller there would hand admin to the approval daemon.
const deployer = address("g1xxcmcydwrthfxhhxpgrk85pmk3u7m0wa2vf0v3")

func init(cur realm) {
	admin = deployer
	agent = deployer
}

// CreateRule locks the ugnot attached to this call under a new rule and
// returns its id. Only a direct user call is accepted: unsafe.OriginSend
// describes a real receipt at this realm only when the caller is a pure
// EOA; an intermediate realm could otherwise spend the envelope elsewhere
// and leave a phantom payment backing the rule.
func CreateRule(cur realm, recipient address, symbol string, direction int, thresholdMicro int64, amountPerExec int64, intervalSec int64, expiresUnix int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	symbol = normalizeSymbol(symbol)
	require(direction == DirAtOrBelow || direction == DirAtOrAbove, "direction must be -1 or 1")
	require(thresholdMicro > 0, "threshold must be positive")
	require(amountPerExec > 0, "amount per execution must be positive")
	require(intervalSec >= 0, "interval must not be negative")
	require(expiresUnix > time.Now().Unix(), "expiry must be in the future")
	require(recipient != "", "recipient required")

	sent := unsafe.OriginSend()
	locked := sent.AmountOf("ugnot")
	require(locked > 0, "attach ugnot to lock")
	require(len(sent) == 1, "only ugnot accepted")
	require(amountPerExec <= locked, "amount per execution exceeds locked amount")
	if intervalSec == 0 {
		require(amountPerExec == locked, "one-shot rule must pay out the full locked amount")
	}

	r := &rule{
		id:             len(rules) + 1,
		owner:          cur.Previous().Address(),
		recipient:      recipient,
		symbol:         symbol,
		direction:      direction,
		thresholdMicro: thresholdMicro,
		amountPerExec:  amountPerExec,
		remaining:      locked,
		intervalSec:    intervalSec,
		expiresUnix:    expiresUnix,
		active:         true,
	}
	rules = append(rules, r)
	return r.id
}

// PostPrice attests the latest observed price for a symbol. Only the
// registered agent may post; observations must be strictly newer than the
// previous one for the symbol (anti-replay) and not from the future.
func PostPrice(cur realm, symbol string, priceMicro int64, observedUnix int64) {
	require(agent != "" && cur.Previous().Address() == agent, "only the registered agent may post prices")
	symbol = normalizeSymbol(symbol)
	require(priceMicro > 0, "price must be positive")
	now := time.Now().Unix()
	require(observedUnix <= now+300, "price observation is from the future")
	require(observedUnix >= now-3600, "price observation is too old")

	for _, p := range prices {
		if p.symbol == symbol {
			require(observedUnix > p.observedUnix, "stale or replayed price observation")
			p.priceMicro = priceMicro
			p.observedUnix = observedUnix
			p.attester = agent
			return
		}
	}
	prices = append(prices, &price{symbol: symbol, priceMicro: priceMicro, observedUnix: observedUnix, attester: agent})
}

// Execute pays out one instalment of a rule if its price condition holds
// against a fresh attested price. Anyone may call it. Returns ugnot paid.
func Execute(cur realm, id int) int64 {
	r := mustRule(id)
	require(r.active, "rule is not active")
	now := time.Now().Unix()
	require(now < r.expiresUnix, "rule has expired")
	if r.intervalSec > 0 && r.lastExecUnix > 0 {
		require(now >= r.lastExecUnix+r.intervalSec, "DCA interval has not elapsed")
	}
	p := priceOf(r.symbol)
	require(p != nil, "no attested price for symbol")
	require(now-p.observedUnix <= maxPriceAgeSec, "attested price is stale")
	if r.direction == DirAtOrBelow {
		require(p.priceMicro <= r.thresholdMicro, "price condition not met")
	} else {
		require(p.priceMicro >= r.thresholdMicro, "price condition not met")
	}

	amount := r.amountPerExec
	if amount > r.remaining {
		amount = r.remaining
	}
	require(amount > 0, "nothing left to pay")

	// Effects before interaction: update state, then send.
	r.remaining -= amount
	r.execCount++
	r.lastExecUnix = now
	if r.intervalSec == 0 || r.remaining == 0 {
		r.active = false
	}
	executions = append(executions, execution{ruleID: r.id, recipient: r.recipient, amount: amount, priceMicro: p.priceMicro, unix: now})

	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), r.recipient, coins(amount))
	return amount
}

// CancelRule refunds the unspent remainder to the rule owner.
func CancelRule(cur realm, id int) int64 {
	r := mustRule(id)
	require(cur.Previous().Address() == r.owner, "only the rule owner may cancel")
	require(r.active, "rule is not active")
	refund := r.remaining
	r.remaining = 0
	r.active = false
	if refund > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), r.owner, coins(refund))
	}
	return refund
}

// SetAgent rotates the price-attester address. Admin only; if admin was
// never bound (local/test context), the first caller becomes admin+agent.
func SetAgent(cur realm, newAgent address) {
	caller := cur.Previous().Address()
	if admin == "" {
		admin = caller
	} else {
		require(caller == admin, "only admin may set the agent")
	}
	require(newAgent != "", "agent address required")
	agent = newAgent
}

// Agent returns the current price-attester address.
func Agent() address { return agent }

// PriceOf returns the latest attested price for a symbol.
func PriceOf(symbol string) (int64, int64, bool) {
	p := priceOf(normalizeSymbol(symbol))
	if p == nil {
		return 0, 0, false
	}
	return p.priceMicro, p.observedUnix, true
}

// RuleCount returns how many rules have ever been created.
func RuleCount() int { return len(rules) }

// Render is the public dashboard: rules, attested prices, recent payouts.
// Only validated symbols, addresses and numbers are rendered.
func Render(path string) string {
	var b strings.Builder
	if strings.HasPrefix(path, "rule/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "rule/"))
		if err != nil || id < 1 || id > len(rules) {
			return "404: unknown rule"
		}
		b.WriteString("# RulePay rule " + strconv.Itoa(id) + "\n\n")
		b.WriteString(ruleLine(rules[id-1]) + "\n")
		return b.String()
	}
	if path != "" {
		return "404"
	}
	b.WriteString("# RulePay\n\n")
	b.WriteString("Conditional payments executed by the realm, not by the agent. ")
	b.WriteString("Lock ugnot with a price rule; when the attested price crosses your threshold, anyone can trigger the payout.\n\n")
	b.WriteString("Price attester: `" + string(agent) + "`\n\n")

	b.WriteString("## Attested prices\n\n")
	if len(prices) == 0 {
		b.WriteString("_none yet_\n\n")
	}
	for _, p := range prices {
		b.WriteString("- " + p.symbol + ": " + formatMicroUSD(p.priceMicro) + " (observed unix " + strconv.FormatInt(p.observedUnix, 10) + ")\n")
	}

	b.WriteString("\n## Rules\n\n")
	if len(rules) == 0 {
		b.WriteString("_none yet_\n")
	}
	for _, r := range rules {
		b.WriteString("- " + ruleLine(r) + "\n")
	}

	b.WriteString("\n## Recent executions\n\n")
	if len(executions) == 0 {
		b.WriteString("_none yet_\n")
	}
	start := len(executions) - 10
	if start < 0 {
		start = 0
	}
	for i := len(executions) - 1; i >= start; i-- {
		e := executions[i]
		b.WriteString("- rule " + strconv.Itoa(e.ruleID) + " paid " + strconv.FormatInt(e.amount, 10) + "ugnot to `" + string(e.recipient) + "` at " + formatMicroUSD(e.priceMicro) + " (unix " + strconv.FormatInt(e.unix, 10) + ")\n")
	}
	return b.String()
}

func ruleLine(r *rule) string {
	cond := "<="
	if r.direction == DirAtOrAbove {
		cond = ">="
	}
	kind := "one-shot"
	if r.intervalSec > 0 {
		kind = "DCA every " + strconv.FormatInt(r.intervalSec, 10) + "s"
	}
	status := "active"
	if !r.active {
		status = "closed"
	}
	return "rule " + strconv.Itoa(r.id) + " [" + status + ", " + kind + "] pay " +
		strconv.FormatInt(r.amountPerExec, 10) + "ugnot to `" + string(r.recipient) +
		"` when " + r.symbol + " " + cond + " " + formatMicroUSD(r.thresholdMicro) +
		"; locked remaining " + strconv.FormatInt(r.remaining, 10) + "ugnot; executions " +
		strconv.Itoa(r.execCount) + "; owner `" + string(r.owner) + "`; expires unix " +
		strconv.FormatInt(r.expiresUnix, 10)
}

func formatMicroUSD(micro int64) string {
	whole := micro / 1_000_000
	frac := micro % 1_000_000
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	return "$" + strconv.FormatInt(whole, 10) + "." + fs
}

func normalizeSymbol(s string) string {
	s = strings.ToUpper(strings.TrimSpace(s))
	require(len(s) >= 2 && len(s) <= 12, "symbol length must be 2-12")
	for i := 0; i < len(s); i++ {
		c := s[i]
		require((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-', "symbol must be A-Z, 0-9 or -")
	}
	return s
}

func priceOf(symbol string) *price {
	for _, p := range prices {
		if p.symbol == symbol {
			return p
		}
	}
	return nil
}

func mustRule(id int) *rule {
	require(id >= 1 && id <= len(rules), "unknown rule id")
	return rules[id-1]
}

func coins(amount int64) chain.Coins {
	return chain.Coins{{Denom: "ugnot", Amount: amount}}
}

func require(ok bool, msg string) {
	if !ok {
		panic(msg)
	}
}
