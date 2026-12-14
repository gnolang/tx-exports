// Package oddfaber implements a self-contained pari-mutuel prediction market.
//
// Anyone can create a market with a yes/no question and a closing time.
// Users bet ugnot on YES or NO; the relative size of the two pools sets the
// live odds. When the market closes the creator resolves it, and winners
// split the entire pot in proportion to their stake.
//
// Pari-mutuel model (no house, no order book):
//
//	implied probability of YES = yesPool / totalPool
//	payout for a winner        = stake * totalPool / winningPool
//
// If a market is never resolved, anyone can reclaim their stake once a refund
// grace period has elapsed after the close time.
package oddfaber

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Betting sides accepted as strings from users.
const (
	SideYes = "yes"
	SideNo  = "no"
)

// Outcome of a market. Unresolved is the zero value.
type Outcome int

const (
	Unresolved Outcome = 0
	YesWon     Outcome = 1
	NoWon      Outcome = 2
)

var (
	// markets maps a decimal id string to *Market.
	markets avl.Tree

	// nextID is the next market id to hand out.
	nextID int

	// realmPath is captured at init so Render can build links.
	realmPath string

	// Bounds and safety timings.
	refundGrace   = 24 * time.Hour
	minCloseDelay = time.Minute
	maxCloseDelay = 365 * 24 * time.Hour

	// maxStake caps a single bet so payout math stays well inside int64.
	maxStake int64 = 1_000_000_000_000 // 1,000,000 GNOT in ugnot
)

// Position is a single bettor's holding on one side of a market.
type Position struct {
	Bettor  address
	Amount  int64
	Claimed bool
}

// Market is a single yes/no prediction market.
type Market struct {
	ID        int
	Question  string
	Creator   address
	OpenTime  time.Time
	CloseTime time.Time
	Outcome   Outcome
	YesPool   int64
	NoPool    int64
	Yes       avl.Tree // addr key -> *Position
	No        avl.Tree // addr key -> *Position
}

func init(cur realm) {
	realmPath = cur.PkgPath()
}

// ----------------------------------------------------------------------------
// Write API (crossing functions)
// ----------------------------------------------------------------------------

// CreateMarket opens a new yes/no market that closes after closeInMinutes.
// It returns the new market id.
func CreateMarket(cur realm, question string, closeInMinutes int64) int {
	require(cur.Previous().IsUserCall(), errUserCallOnly)
	question = strings.TrimSpace(question)
	require(question != "", "question is required")
	require(len(question) <= 280, "question too long (max 280 chars)")

	delay := time.Duration(closeInMinutes) * time.Minute
	require(delay >= minCloseDelay, "close time must be at least 1 minute out")
	require(delay <= maxCloseDelay, "close time is too far out")

	now := time.Now()
	nextID++
	m := &Market{
		ID:        nextID,
		Question:  question,
		Creator:   cur.Previous().Address(),
		OpenTime:  now,
		CloseTime: now.Add(delay),
		Outcome:   Unresolved,
	}
	markets.Set(marketKey(m.ID), m)
	return m.ID
}

// Bet places a bet on side ("yes" or "no") for market id, using the ugnot
// attached to the transaction with `-send`. A bettor may bet more than once;
// amounts accumulate into a single position per side.
func Bet(cur realm, id int, side string) {
	require(cur.Previous().IsUserCall(), errUserCallOnly)
	m := mustMarket(id)
	require(m.Outcome == Unresolved, "market is already resolved")
	require(time.Now().Before(m.CloseTime), "market is closed")

	side = strings.ToLower(strings.TrimSpace(side))
	require(side == SideYes || side == SideNo, "side must be \"yes\" or \"no\"")

	amount := receivedUgnot()
	require(amount > 0, "attach ugnot to bet, e.g. -send 10ugnot")
	require(amount <= maxStake, "stake too large")

	bettor := cur.Previous().Address()
	key := addrKey(bettor)

	if side == SideYes {
		m.YesPool += amount
		accumulate(&m.Yes, key, bettor, amount)
	} else {
		m.NoPool += amount
		accumulate(&m.No, key, bettor, amount)
	}
}

// Resolve sets the winning outcome of a market. Only the creator may resolve,
// and only after the market has closed.
func Resolve(cur realm, id int, outcome string) {
	require(cur.Previous().IsUserCall(), errUserCallOnly)
	m := mustMarket(id)
	require(m.Outcome == Unresolved, "market is already resolved")
	require(cur.Previous().Address() == m.Creator, "only the creator can resolve")
	require(time.Now().After(m.CloseTime), "market is still open")

	outcome = strings.ToLower(strings.TrimSpace(outcome))
	switch outcome {
	case SideYes:
		m.Outcome = YesWon
	case SideNo:
		m.Outcome = NoWon
	default:
		panic("outcome must be \"yes\" or \"no\"")
	}
}

// Claim pays out a winning position, or refunds a stake if the market is
// unresolved and past the refund grace period.
func Claim(cur realm, id int) {
	require(cur.Previous().IsUserCall(), errUserCallOnly)
	m := mustMarket(id)
	caller := cur.Previous().Address()

	// Refund mode: still unresolved and the grace period has elapsed.
	if m.Outcome == Unresolved {
		require(time.Now().After(m.CloseTime.Add(refundGrace)), "market is not resolved yet")
		refunded := refundPosition(cur, &m.Yes, caller)
		refunded = refundPosition(cur, &m.No, caller) || refunded
		require(refunded, "nothing to refund")
		return
	}

	// Resolved: only winners can claim.
	var winning *avl.Tree
	var winningPool int64
	if m.Outcome == YesWon {
		winning = &m.Yes
		winningPool = m.YesPool
	} else {
		winning = &m.No
		winningPool = m.NoPool
	}

	raw := winning.Get(addrKey(caller))
	require(raw != nil, "no winning position on this market")
	pos := raw.(*Position)
	require(!pos.Claimed, "already claimed")

	payout := mulDiv(pos.Amount, m.TotalPool(), winningPool)
	pos.Claimed = true
	require(payout > 0, "nothing to claim")
	sendUgnot(cur, caller, payout)
}

// ----------------------------------------------------------------------------
// Rendering
// ----------------------------------------------------------------------------

// Render draws the market list on the home path and a single market on
// "<id>". gnoweb renders this Markdown for the user.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "404: no such page\n"
	}
	m := marketByID(id)
	if m == nil {
		return "404: market not found\n"
	}
	return m.render()
}

func renderHome() string {
	out := "# OddFaber\n\n"
	out += "Pari-mutuel prediction markets, on-chain. Bet **YES** or **NO**; the pool sets the odds.\n\n"
	out += "Create a market: Actions tab -> `CreateMarket(question, closeInMinutes)`.\n\n"
	out += "Bet: `Bet(id, \"yes\")` with `-send <N>ugnot`. Resolve (creator): `Resolve(id, \"yes\")`. Claim: `Claim(id)`.\n\n"
	out += "| # | Question | YES | NO | Pool (GNOT) | Status |\n"
	out += "|---|---|---|---|---|---|\n"

	if markets.Size() == 0 {
		out += "| - | _No markets yet. Create the first one._ | - | - | - | - |\n"
	} else {
		markets.Iterate("", "", func(key string, value any) bool {
			m := value.(*Market)
			out += m.summaryRow()
			return false
		})
	}
	out += "\n"
	if realmPath != "" {
		out += "Open a market at its URL id, e.g. `" + baseURL() + "/1`.\n"
	}
	return out
}

// baseURL returns the gnoweb base path for this realm, without a trailing id.
func baseURL() string {
	base := realmPath
	if strings.HasPrefix(base, "gno.land/") {
		base = "/" + strings.TrimPrefix(base, "gno.land/")
	}
	return base
}

func (m *Market) render() string {
	total := m.TotalPool()
	yesPct, noPct := sharePercents(m.YesPool, m.NoPool)

	out := ufmt.Sprintf("# Market #%d\n\n", m.ID)
	out += "**" + m.Question + "**\n\n"
	out += ufmt.Sprintf("- Status: **%s**\n", m.status())
	out += ufmt.Sprintf("- Creator: %s\n", addrKey(m.Creator))
	out += ufmt.Sprintf("- Closes: %s\n", m.CloseTime.Format("2006-01-02 15:04 MST"))
	if time.Now().Before(m.CloseTime) {
		out += ufmt.Sprintf("- Time left: %s\n", time.Until(m.CloseTime).String())
	}
	out += ufmt.Sprintf("- Bettors: %d\n", m.Yes.Size()+m.No.Size())
	out += "\n"
	out += "| Side | Pool | Share | Payout multiple |\n"
	out += "|---|---|---|---|\n"
	out += ufmt.Sprintf("| YES | %s GNOT | %d%% | %sx |\n", gnotStr(m.YesPool), yesPct, oddsStr(m.YesPool, total))
	out += ufmt.Sprintf("| NO | %s GNOT | %d%% | %sx |\n", gnotStr(m.NoPool), noPct, oddsStr(m.NoPool, total))
	out += ufmt.Sprintf("| **Total** | **%s GNOT** | 100%% | - |\n\n", gnotStr(total))

	if m.Outcome != Unresolved {
		winName, winPool := "YES", m.YesPool
		if m.Outcome == NoWon {
			winName, winPool = "NO", m.NoPool
		}
		out += "**" + winName + " won.** Each 1 GNOT staked on " + winName + " pays " +
			oddsStr(winPool, total) + " GNOT.\n\n"
	} else if time.Now().Before(m.CloseTime) {
		out += "Odds are live and move as bets arrive; the final payout is set by the pools at close.\n\n"
	}

	out += "### How to play\n"
	switch {
	case m.Outcome == Unresolved && time.Now().Before(m.CloseTime):
		out += "- Bet: Actions -> `Bet(" + strconv.Itoa(m.ID) + ", \"yes\")` with `-send N ugnot`\n"
		out += "- The creator resolves after close: `Resolve(" + strconv.Itoa(m.ID) + ", \"yes\")` or `\"no\"`\n"
	case m.Outcome == Unresolved && time.Now().After(m.CloseTime.Add(refundGrace)):
		out += "- No resolution yet: everyone can reclaim their stake with `Claim(" + strconv.Itoa(m.ID) + ")`.\n"
	case m.Outcome == Unresolved:
		out += "- Market closed. The creator resolves with `Resolve(" + strconv.Itoa(m.ID) + ", \"yes\")` or `\"no\"`.\n"
	default:
		out += "- Winners claim with `Claim(" + strconv.Itoa(m.ID) + ")`.\n"
	}
	return out
}

func (m *Market) summaryRow() string {
	yesPct, noPct := sharePercents(m.YesPool, m.NoPool)
	return ufmt.Sprintf("| [%d](%s) | %s | %d%% | %d%% | %s | %s |\n",
		m.ID, marketURL(m.ID), m.Question, yesPct, noPct, gnotStr(m.TotalPool()), m.status())
}

func (m *Market) status() string {
	switch {
	case m.Outcome == YesWon:
		return "Resolved: YES"
	case m.Outcome == NoWon:
		return "Resolved: NO"
	case time.Now().After(m.CloseTime.Add(refundGrace)):
		return "Refund mode (unresolved)"
	case time.Now().After(m.CloseTime):
		return "Closed, awaiting resolution"
	default:
		return "Open"
	}
}

// TotalPool returns the total ugnot currently bet on the market.
func (m *Market) TotalPool() int64 {
	return m.YesPool + m.NoPool
}

// ----------------------------------------------------------------------------
// Helpers
// ----------------------------------------------------------------------------

const errUserCallOnly = "only direct user calls (maketx call) are accepted"

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

func addrKey(a address) string {
	return ufmt.Sprintf("%s", a)
}

func marketKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 9 {
		s = "0" + s
	}
	return s
}

func marketByID(id int) *Market {
	raw := markets.Get(marketKey(id))
	if raw == nil {
		return nil
	}
	return raw.(*Market)
}

func mustMarket(id int) *Market {
	m := marketByID(id)
	require(m != nil, "market not found")
	return m
}

func accumulate(tree *avl.Tree, key string, bettor address, amount int64) {
	if raw := tree.Get(key); raw != nil {
		raw.(*Position).Amount += amount
		return
	}
	tree.Set(key, &Position{Bettor: bettor, Amount: amount})
}

func refundPosition(cur realm, tree *avl.Tree, caller address) bool {
	raw := tree.Get(addrKey(caller))
	if raw == nil {
		return false
	}
	pos := raw.(*Position)
	if pos.Claimed {
		return false
	}
	pos.Claimed = true
	if pos.Amount > 0 {
		sendUgnot(cur, caller, pos.Amount)
	}
	return true
}

// receivedUgnot sums the ugnot attached to the incoming transaction.
// Called only after a user-call check, so OriginSend describes real coins.
func receivedUgnot() int64 {
	var amount int64
	for _, coin := range unsafe.OriginSend() {
		require(coin.Denom == "ugnot", "only ugnot is accepted")
		amount += coin.Amount
	}
	return amount
}

// sendUgnot moves amount ugnot from the realm balance to to.
func sendUgnot(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// mulDiv returns (a*b)/c with reduced overflow compared to multiplying first.
func mulDiv(a, b, c int64) int64 {
	if c <= 0 {
		return 0
	}
	q := a / c
	r := a % c
	return q*b + (r*b)/c
}

// sharePercents returns the integer percentages of the yes and no pools.
func sharePercents(yes, no int64) (int, int) {
	total := yes + no
	if total <= 0 {
		return 50, 50
	}
	y := int(yes * 100 / total)
	return y, 100 - y
}

// gnotStr formats ugnot as a GNOT string with up to two decimals.
func gnotStr(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	cents := frac / 10_000
	s := strconv.FormatInt(cents, 10)
	if len(s) < 2 {
		s = "0" + s
	}
	return strconv.FormatInt(whole, 10) + "." + s
}

// oddsStr returns the decimal payout multiple (total/pool) as a string.
func oddsStr(pool, total int64) string {
	if pool <= 0 || total <= 0 {
		return "-"
	}
	// hundredths of the multiple
	v := mulDiv(total, 100, pool)
	return strconv.FormatInt(v/100, 10) + "." + pad2(v%100)
}

func pad2(v int64) string {
	s := strconv.FormatInt(v, 10)
	if len(s) < 2 {
		return "0" + s
	}
	return s
}

// marketURL builds the gnoweb path for a market id.
func marketURL(id int) string {
	return baseURL() + "/" + strconv.Itoa(id)
}
