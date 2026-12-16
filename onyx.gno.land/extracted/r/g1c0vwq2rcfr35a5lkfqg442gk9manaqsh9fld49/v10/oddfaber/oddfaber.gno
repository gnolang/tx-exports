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
	"chain/runtime"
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

// bannerDataURI is an inline SVG banner; gnoweb permits data:image/svg+xml.
const bannerDataURI = "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSI4MDAiIGhlaWdodD0iMTIwIiB2aWV3Qm94PSIwIDAgODAwIDEyMCI+PGRlZnM+PGxpbmVhckdyYWRpZW50IGlkPSJiZyIgeDE9IjAiIHkxPSIwIiB4Mj0iMSIgeTI9IjEiPjxzdG9wIG9mZnNldD0iMCIgc3RvcC1jb2xvcj0iIzBiMTAyMCIvPjxzdG9wIG9mZnNldD0iMC41NSIgc3RvcC1jb2xvcj0iIzNiMWQ4ZiIvPjxzdG9wIG9mZnNldD0iMSIgc3RvcC1jb2xvcj0iIzA4OTFiMiIvPjwvbGluZWFyR3JhZGllbnQ+PHJhZGlhbEdyYWRpZW50IGlkPSJnbG93IiBjeD0iMC44NSIgY3k9IjAuMiIgcj0iMC45Ij48c3RvcCBvZmZzZXQ9IjAiIHN0b3AtY29sb3I9IiMyMmQzZWUiIHN0b3Atb3BhY2l0eT0iMC41Ii8+PHN0b3Agb2Zmc2V0PSIxIiBzdG9wLWNvbG9yPSIjMjJkM2VlIiBzdG9wLW9wYWNpdHk9IjAiLz48L3JhZGlhbEdyYWRpZW50PjwvZGVmcz48cmVjdCB3aWR0aD0iODAwIiBoZWlnaHQ9IjEyMCIgcng9IjE2IiBmaWxsPSJ1cmwoI2JnKSIvPjxyZWN0IHdpZHRoPSI4MDAiIGhlaWdodD0iMTIwIiByeD0iMTYiIGZpbGw9InVybCgjZ2xvdykiLz48ZyBvcGFjaXR5PSIwLjkiPjxyZWN0IHg9IjYyOCIgeT0iMzAiIHdpZHRoPSIxNiIgaGVpZ2h0PSI2MCIgcng9IjUiIGZpbGw9IiMyMmQzZWUiLz48cmVjdCB4PSI2NTQiIHk9IjQ0IiB3aWR0aD0iMTYiIGhlaWdodD0iNDYiIHJ4PSI1IiBmaWxsPSIjYTc4YmZhIi8+PHJlY3QgeD0iNjgwIiB5PSIzNiIgd2lkdGg9IjE2IiBoZWlnaHQ9IjU0IiByeD0iNSIgZmlsbD0iIzIyZDNlZSIgb3BhY2l0eT0iMC43NSIvPjxyZWN0IHg9IjcwNiIgeT0iNTIiIHdpZHRoPSIxNiIgaGVpZ2h0PSIzOCIgcng9IjUiIGZpbGw9IiNhNzhiZmEiIG9wYWNpdHk9IjAuNzUiLz48cmVjdCB4PSI3MzIiIHk9IjQyIiB3aWR0aD0iMTYiIGhlaWdodD0iNDgiIHJ4PSI1IiBmaWxsPSIjMjJkM2VlIiBvcGFjaXR5PSIwLjUiLz48L2c+PHRleHQgeD0iMzIiIHk9IjU4IiBmb250LWZhbWlseT0iSW50ZXIsIHN5c3RlbS11aSwgLWFwcGxlLXN5c3RlbSwgU2Vnb2UgVUksIHNhbnMtc2VyaWYiIGZvbnQtc2l6ZT0iMjYiIGZvbnQtd2VpZ2h0PSI3MDAiIGZpbGw9IiNmZmZmZmYiPlRoZSBjcm93ZCBmb3JnZXMgdGhlIG9kZHM8L3RleHQ+PHRleHQgeD0iMzMiIHk9Ijg2IiBmb250LWZhbWlseT0iSW50ZXIsIHN5c3RlbS11aSwgLWFwcGxlLXN5c3RlbSwgU2Vnb2UgVUksIHNhbnMtc2VyaWYiIGZvbnQtc2l6ZT0iMTUiIGZpbGw9IiNjN2QyZmUiPlBhcmktbXV0dWVsIHByZWRpY3Rpb24gbWFya2V0cyDCtyBubyBob3VzZSwgbm8gZmVlczwvdGV4dD48cmVjdCB4PSIzMiIgeT0iMTAwIiB3aWR0aD0iNzM2IiBoZWlnaHQ9IjEuNSIgcng9IjAuNzUiIGZpbGw9IiNmZmZmZmYiIG9wYWNpdHk9IjAuMTIiLz48L3N2Zz4="

func renderHome() string {
	var b strings.Builder
	b.WriteString("# OddFaber\n\n")
	b.WriteString("![" + "OddFaber" + "](" + bannerDataURI + ")\n\n")
	b.WriteString("> **The crowd forges the odds.**\n>\n")
	b.WriteString("> Pari-mutuel prediction markets, on-chain. Bet **YES** or **NO** on a question and the pool sets the payout. No house, no order book, no fees.\n\n")
	b.WriteString("---\n\n")

	if markets.Size() == 0 {
		b.WriteString("## Markets\n\n")
		b.WriteString("_No markets yet._ Open the **Actions** tab and create the first one:\n\n")
		b.WriteString("`CreateMarket(\"Will OddFaber reach the moon?\", 1440)`\n\n")
	} else {
		b.WriteString("## Markets\n\n")
		b.WriteString("_Tap a card to open the market and place a bet._\n\n")
		markets.Iterate("", "", func(key string, value any) bool {
			m := value.(*Market)
			b.WriteString("[![Market #" + strconv.Itoa(m.ID) + " odds card](" + m.cardSVG() + ")](" + marketURL(m.ID) + ")\n\n")
			return false
		})
	}

	b.WriteString("---\n\n")
	b.WriteString("### How it works\n\n")
	b.WriteString("1. **Create a market** - ask a yes/no question and choose when it closes.\n")
	b.WriteString("2. **Bet YES or NO** - stake GNOT on your side; the two pools set the payout odds.\n")
	b.WriteString("3. **Resolve** - after close, the market creator declares the winning side.\n")
	b.WriteString("4. **Claim** - winners split the whole pot. If a market is never resolved, everyone can reclaim their stake after 24 hours.\n\n")
	b.WriteString("Every action happens in the **Actions** tab or with one `gnokey` command. New to Gno? Open any market - it has a **5-minute walkthrough** that installs the wallet and places your first bet.\n")
	return b.String()
}

// baseURL returns the gnoweb base path for this realm, without a trailing id.
func baseURL() string {
	base := realmPath
	if strings.HasPrefix(base, "gno.land/") {
		base = "/" + strings.TrimPrefix(base, "gno.land/")
	}
	return base
}

// chainInfo returns the chain id and RPC endpoint used in copy-paste commands.
func chainInfo() (string, string) {
	id := runtime.ChainID()
	switch id {
	case "gnoland-1":
		return id, "https://rpc.gno.land:443"
	case "onyx-1":
		return id, "https://rpc.onyx.testnets.gno.land:443"
	default:
		return id, "https://rpc.onyx.testnets.gno.land:443"
	}
}

// betCommand renders the exact gnokey command a user can paste to bet.
func betCommand(id int, side string) string {
	chainID, remote := chainInfo()
	return "gnokey maketx call -pkgpath " + realmPath +
		" -func Bet -args " + strconv.Itoa(id) + " -args " + side +
		" -send 1000000ugnot -gas-fee 200000ugnot -gas-wanted 10000000" +
		" -chainid " + chainID + " -remote " + remote + " mykey"
}

func (m *Market) render() string {
	total := m.TotalPool()

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Market #%d\n\n", m.ID))
	b.WriteString("![Market #" + strconv.Itoa(m.ID) + " odds card](" + m.cardSVG() + ")\n\n")
	b.WriteString(ufmt.Sprintf("## %s\n\n", m.Question))
	b.WriteString(ufmt.Sprintf("> %s **%s**", m.statusIcon(), m.status()))
	if time.Now().Before(m.CloseTime) {
		b.WriteString(ufmt.Sprintf(" · closes %s · **%s left**", m.CloseTime.Format("2006-01-02 15:04 MST"), time.Until(m.CloseTime).Round(time.Second).String()))
	} else {
		b.WriteString(ufmt.Sprintf(" · closed %s", m.CloseTime.Format("2006-01-02 15:04 MST")))
	}
	b.WriteString(ufmt.Sprintf("\n>\n> Creator `%s` · **%d** bettors · pool **%s GNOT**\n\n", addrKey(m.Creator), m.Yes.Size()+m.No.Size(), gnotStr(total)))

	b.WriteString("### Odds\n\n")
	b.WriteString("![Live odds for Market #" + strconv.Itoa(m.ID) + "](" + m.oddsSVG() + ")\n\n")

	if m.Outcome != Unresolved {
		winName, winPool := "YES", m.YesPool
		if m.Outcome == NoWon {
			winName, winPool = "NO", m.NoPool
		}
		b.WriteString("> **" + winName + " won.** Each 1 GNOT staked on " + winName + " pays " +
			oddsStr(winPool, total) + " GNOT.\n\n")
	} else if time.Now().Before(m.CloseTime) {
		b.WriteString("Odds are live and move as bets arrive; the final payout is set by the pools at close.\n\n")
	}

	b.WriteString("### How to play\n")
	switch {
	case m.Outcome == Unresolved && time.Now().Before(m.CloseTime):
		b.WriteString("- **To bet:** run the command in the walkthrough below (the **Actions** tab can build it for you).\n")
		b.WriteString("- 1 GNOT = 1,000,000 ugnot. The `-send` amount is your stake; `-args " + strconv.Itoa(m.ID) + "` is this market.\n")
		b.WriteString("- After close, the creator declares the result; winners then claim their payout.\n\n")
		b.WriteString("#### First bet in 5 minutes\n\n")
		b.WriteString("1. **Install gnokey** (the Gno wallet), once: `curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh` then `export PATH=\"$PATH:$HOME/.gno/bin\"`.\n")
		b.WriteString("2. **Create a key** (once): `gnokey add mykey` - save the seed phrase it prints.\n")
		chainID, _ := chainInfo()
		if chainID == "onyx-1" {
			b.WriteString("3. **Get free testnet GNOT:** request tokens at https://faucet.gno.land for the address shown by `gnokey list`.\n")
		} else {
			b.WriteString("3. **Fund the wallet:** send real GNOT to the address shown by `gnokey list`.\n")
		}
		b.WriteString("4. **Place this bet** - replace `mykey` with your key name and run:\n\n")
		b.WriteString("```sh\n" + betCommand(m.ID, "yes") + "\n```\n\n")
		b.WriteString("Swap `yes` for `no` to back NO, and change `-send 1000000ugnot` to stake a different amount. Reload this page and your stake shows up in the pools.\n")
	case m.Outcome == Unresolved && time.Now().After(m.CloseTime.Add(refundGrace)):
		b.WriteString("- No result was declared, so everyone can reclaim their stake: run `Claim(" + strconv.Itoa(m.ID) + ")` (the Actions tab can build the command).\n")
	case m.Outcome == Unresolved:
		b.WriteString("- Market closed. The creator declares the result: run `Resolve(" + strconv.Itoa(m.ID) + ", \"yes\")` or `\"no\"` (the Actions tab can build the command).\n")
	default:
		b.WriteString("- Winners claim their payout: run `Claim(" + strconv.Itoa(m.ID) + ")` (the Actions tab can build the command).\n")
	}
	return b.String()
}

func (m *Market) summaryRow() string {
	yesPct, noPct := sharePercents(m.YesPool, m.NoPool)
	return ufmt.Sprintf("| [%d](%s) | %s | %d%% | %d%% | %s | %s %s |\n",
		m.ID, marketURL(m.ID), m.Question, yesPct, noPct, gnotStr(m.TotalPool()), m.statusIcon(), m.status())
}

// statusIcon returns a compact unicode marker for the market state.
func (m *Market) statusIcon() string {
	switch {
	case m.Outcome == YesWon:
		return "✓"
	case m.Outcome == NoWon:
		return "✗"
	case time.Now().After(m.CloseTime.Add(refundGrace)):
		return "↺"
	case time.Now().After(m.CloseTime):
		return "◔"
	default:
		return "●"
	}
}

// bar renders a unicode meter for pct (0-100) across the given width.
func bar(pct, width int) string {
	if width <= 0 {
		return ""
	}
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}
	filled := (pct*width + 50) / 100
	var b strings.Builder
	for i := 0; i < width; i++ {
		if i < filled {
			b.WriteString("█")
		} else {
			b.WriteString("░")
		}
	}
	return b.String()
}

// svgDataURI percent-encodes an SVG for use as an inline Markdown image.
// gnoweb allows data:image/svg+xml images.
func svgDataURI(svg string) string {
	const hex = "0123456789ABCDEF"
	out := "data:image/svg+xml;charset=utf-8,"
	for i := 0; i < len(svg); i++ {
		c := svg[i]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.' || c == '~' {
			out += string(c)
		} else {
			out += "%" + string(hex[c>>4]) + string(hex[c&0x0f])
		}
	}
	return out
}

func xmlEscape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '&':
			out += "&amp;"
		case '<':
			out += "&lt;"
		case '>':
			out += "&gt;"
		default:
			out += string(s[i])
		}
	}
	return out
}

// truncateBytes shortens s to at most max bytes without splitting a rune.
func truncateBytes(s string, max int) string {
	if len(s) <= max {
		return s
	}
	i := max
	for i > 0 && s[i]&0xc0 == 0x80 {
		i--
	}
	return s[:i] + "..."
}

func payoutLabel(pool, total int64) string {
	if pool <= 0 || total <= 0 {
		return "no stake yet"
	}
	return oddsStr(pool, total) + "x payout"
}

func (m *Market) cardStatus() (string, string) {
	switch {
	case m.Outcome == YesWon:
		return "RESOLVED: YES", "#34d399"
	case m.Outcome == NoWon:
		return "RESOLVED: NO", "#f87171"
	case time.Now().After(m.CloseTime.Add(refundGrace)):
		return "REFUND MODE", "#f87171"
	case time.Now().After(m.CloseTime):
		return "AWAITING RESOLUTION", "#fbbf24"
	default:
		return "OPEN", "#a5b4fc"
	}
}

// cardSVG builds the dynamic odds card shown at the top of a market page.
func (m *Market) cardSVG() string {
	const font = `font-family="Inter, system-ui, -apple-system, Segoe UI, sans-serif"`
	total := m.TotalPool()
	yesPct, noPct := sharePercents(m.YesPool, m.NoPool)
	status, accent := m.cardStatus()
	q := xmlEscape(truncateBytes(m.Question, 74))
	qSize := 24
	if len(q) > 54 {
		qSize = 19
	}
	yesW := yesPct * 380 / 100
	noW := noPct * 380 / 100
	yesBar := ""
	if yesW > 0 {
		yesBar = `<rect x="120" y="107" width="` + strconv.Itoa(yesW) + `" height="14" rx="7" fill="#34d399"/>`
	}
	noBar := ""
	if noW > 0 {
		noBar = `<rect x="120" y="143" width="` + strconv.Itoa(noW) + `" height="14" rx="7" fill="#f87171"/>`
	}
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="800" height="200" viewBox="0 0 800 200">` +
		`<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="#0b1020"/><stop offset="0.6" stop-color="#1e1b4b"/><stop offset="1" stop-color="#0e7490"/>` +
		`</linearGradient></defs>` +
		`<rect width="800" height="200" rx="18" fill="url(#bg)"/>` +
		`<text x="32" y="40" ` + font + ` font-size="14" font-weight="700" letter-spacing="1.5" fill="` + accent + `">MARKET #` + strconv.Itoa(m.ID) + ` · ` + status + `</text>` +
		`<text x="32" y="76" ` + font + ` font-size="` + strconv.Itoa(qSize) + `" font-weight="700" fill="#ffffff">` + q + `</text>` +
		`<text x="32" y="120" ` + font + ` font-size="16" font-weight="700" fill="#34d399">YES ` + strconv.Itoa(yesPct) + `%</text>` +
		`<rect x="120" y="107" width="380" height="14" rx="7" fill="#1e293b"/>` + yesBar +
		`<text x="520" y="120" ` + font + ` font-size="14" fill="#cbd5e1">` + gnotStr(m.YesPool) + ` GNOT pool · ` + payoutLabel(m.YesPool, total) + `</text>` +
		`<text x="32" y="156" ` + font + ` font-size="16" font-weight="700" fill="#f87171">NO ` + strconv.Itoa(noPct) + `%</text>` +
		`<rect x="120" y="143" width="380" height="14" rx="7" fill="#1e293b"/>` + noBar +
		`<text x="520" y="156" ` + font + ` font-size="14" fill="#cbd5e1">` + gnotStr(m.NoPool) + ` GNOT pool · ` + payoutLabel(m.NoPool, total) + `</text>` +
		`<rect x="32" y="172" width="736" height="1" fill="#ffffff" opacity="0.12"/>` +
		`<text x="32" y="190" ` + font + ` font-size="13" fill="#94a3b8">Pool ` + gnotStr(total) + ` GNOT · closes ` + m.CloseTime.Format("2006-01-02 15:04 MST") + ` · ` + strconv.Itoa(m.Yes.Size()+m.No.Size()) + ` bettors</text>` +
		`</svg>`
	return svgDataURI(svg)
}

// oddsSVG draws the detailed two-row odds panel used on a market page.
func (m *Market) oddsSVG() string {
	const font = `font-family="Inter, system-ui, -apple-system, Segoe UI, sans-serif"`
	total := m.TotalPool()
	yesPct, noPct := sharePercents(m.YesPool, m.NoPool)
	title := "LIVE ODDS"
	if m.Outcome != Unresolved || !time.Now().Before(m.CloseTime) {
		title = "FINAL ODDS"
	}
	yesPay := oddsStr(m.YesPool, total) + "x"
	if m.YesPool <= 0 {
		yesPay = "-"
	}
	noPay := oddsStr(m.NoPool, total) + "x"
	if m.NoPool <= 0 {
		noPay = "-"
	}
	yesW := yesPct * 380 / 100
	noW := noPct * 380 / 100
	yesBar := ""
	if yesW > 0 {
		yesBar = `<rect x="190" y="84" width="` + strconv.Itoa(yesW) + `" height="18" rx="9" fill="#34d399"/>`
	}
	noBar := ""
	if noW > 0 {
		noBar = `<rect x="190" y="140" width="` + strconv.Itoa(noW) + `" height="18" rx="9" fill="#f87171"/>`
	}
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="800" height="240" viewBox="0 0 800 240">` +
		`<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="#0b1020"/><stop offset="0.55" stop-color="#1e1b4b"/><stop offset="1" stop-color="#0e7490"/>` +
		`</linearGradient></defs>` +
		`<rect width="800" height="240" rx="18" fill="url(#bg)"/>` +
		`<text x="32" y="42" ` + font + ` font-size="14" font-weight="700" letter-spacing="1.5" fill="#a5b4fc">` + title + `</text>` +
		`<text x="768" y="42" text-anchor="end" ` + font + ` font-size="13" fill="#94a3b8">payout per 1 GNOT staked</text>` +
		`<text x="32" y="100" ` + font + ` font-size="22" font-weight="700" fill="#34d399">YES</text>` +
		`<text x="32" y="122" ` + font + ` font-size="13" fill="#94a3b8">` + gnotStr(m.YesPool) + ` GNOT staked</text>` +
		`<rect x="190" y="84" width="380" height="18" rx="9" fill="#1e293b"/>` + yesBar +
		`<text x="590" y="100" ` + font + ` font-size="22" font-weight="700" fill="#34d399">` + strconv.Itoa(yesPct) + `%</text>` +
		`<text x="768" y="100" text-anchor="end" ` + font + ` font-size="24" font-weight="700" fill="#ffffff">` + yesPay + `</text>` +
		`<text x="32" y="156" ` + font + ` font-size="22" font-weight="700" fill="#f87171">NO</text>` +
		`<text x="32" y="178" ` + font + ` font-size="13" fill="#94a3b8">` + gnotStr(m.NoPool) + ` GNOT staked</text>` +
		`<rect x="190" y="140" width="380" height="18" rx="9" fill="#1e293b"/>` + noBar +
		`<text x="590" y="156" ` + font + ` font-size="22" font-weight="700" fill="#f87171">` + strconv.Itoa(noPct) + `%</text>` +
		`<text x="768" y="156" text-anchor="end" ` + font + ` font-size="24" font-weight="700" fill="#ffffff">` + noPay + `</text>` +
		`<rect x="32" y="196" width="736" height="1" fill="#ffffff" opacity="0.12"/>` +
		`<text x="32" y="222" ` + font + ` font-size="13" fill="#94a3b8">Total pool ` + gnotStr(total) + ` GNOT · winners split the whole pot · no fees</text>` +
		`</svg>`
	return svgDataURI(svg)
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
	return baseURL() + ":" + strconv.Itoa(id)
}
