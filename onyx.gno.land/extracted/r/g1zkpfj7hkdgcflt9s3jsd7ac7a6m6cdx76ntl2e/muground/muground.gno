// Package muground is MugRound: group bill-splitting with on-chain escrow,
// built for the Gnome Tavern hackathon on Gno.land.
//
// A host opens a "round" for a shared bill (dinner, trip, team lunch): a total
// amount in ugnot and how many people split it. Everyone chips in their share
// (or any amount) directly to the realm, where it sits in escrow. The moment
// the round is fully funded the realm pays the host automatically — no
// chasing people, no trust-me spreadsheet. If plans fall through, the host
// cancels and every contributor is refunded in full, automatically.
//
// Safety notes:
//   - Coin-moving entry points only accept direct user calls
//     (maketx call), so unsafe.OriginSend() always describes coins that
//     really landed at this realm from an EOA.
//   - Payouts/refunds use banker.BankerTypeRealmSend, which can only spend
//     this realm's own balance.
//   - Overpayments are refunded in the same transaction; a round can never
//     collect more than its total.
package muground

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

type status int

const (
	statusOpen status = iota
	statusSettled
	statusCancelled
)

func (s status) String() string {
	switch s {
	case statusOpen:
		return "open"
	case statusSettled:
		return "settled"
	case statusCancelled:
		return "cancelled"
	}
	return "unknown"
}

type contribution struct {
	who    address
	amount int64
}

type round struct {
	id        int
	host      address
	title     string
	total     int64 // ugnot
	people    int
	collected int64 // ugnot currently escrowed (0 after settle/cancel)
	status    status
	parts     []contribution
}

var (
	rounds       []*round
	settledCount int
	settledVol   int64 // total ugnot paid out to hosts
)

// PerShare returns the suggested equal share for a round (ceil division, so
// people × share always covers the total; the last payer overpays less
// because contributions are capped at the remaining amount).
func (r *round) PerShare() int64 {
	return (r.total + int64(r.people) - 1) / int64(r.people)
}

// Remaining returns how much ugnot the round still needs.
func (r *round) Remaining() int64 {
	if r.status != statusOpen {
		return 0
	}
	return r.total - r.collected
}

func (r *round) contributedBy(who address) int64 {
	var sum int64
	for _, p := range r.parts {
		if p.who == who {
			sum += p.amount
		}
	}
	return sum
}

// CreateRound opens a new bill-splitting round and returns its id (from 1).
// totalUgnot is the full bill; people is how many ways it splits.
func CreateRound(cur realm, title string, totalUgnot int64, people int) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 80 {
		panic("title must be 1-80 chars")
	}
	if totalUgnot <= 0 {
		panic("total must be positive")
	}
	if people < 2 || people > 100 {
		panic("people must be 2-100")
	}
	r := &round{
		id:     len(rounds) + 1,
		host:   cur.Previous().Address(),
		title:  title,
		total:  totalUgnot,
		people: people,
		status: statusOpen,
	}
	rounds = append(rounds, r)
	return r.id
}

// Contribute chips in toward a round. Send ugnot with the call
// (-send <amount>ugnot). Any amount up to the remaining total is accepted;
// excess is refunded immediately. When the round reaches its total, the host
// is paid in full in the same transaction.
func Contribute(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	r := mustRound(id)
	if r.status != statusOpen {
		panic("round is not open")
	}
	sent := sentUgnot()
	if sent <= 0 {
		panic("send ugnot with the call")
	}
	caller := cur.Previous().Address()
	accept := sent
	if accept > r.Remaining() {
		accept = r.Remaining()
	}
	r.parts = append(r.parts, contribution{who: caller, amount: accept})
	r.collected += accept

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if refund := sent - accept; refund > 0 {
		b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", refund)))
	}
	if r.collected >= r.total {
		r.status = statusSettled
		payout := r.collected
		r.collected = 0
		settledCount++
		settledVol += payout
		b.SendCoins(cur.Address(), r.host, chain.NewCoins(chain.NewCoin("ugnot", payout)))
	}
}

// CancelRound lets the host abort an open round; every contributor is
// refunded exactly what they put in.
func CancelRound(cur realm, id int) {
	r := mustRound(id)
	if cur.Previous().Address() != r.host {
		panic("only the host can cancel")
	}
	if r.status != statusOpen {
		panic("round is not open")
	}
	r.status = statusCancelled
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, p := range r.parts {
		b.SendCoins(cur.Address(), p.who, chain.NewCoins(chain.NewCoin("ugnot", p.amount)))
	}
	r.collected = 0
}

// RoundInfo returns a one-line summary of a round, handy for scripts/agents.
func RoundInfo(id int) string {
	r := mustRound(id)
	return "round=" + strconv.Itoa(r.id) +
		" status=" + r.status.String() +
		" host=" + string(r.host) +
		" total=" + strconv.FormatInt(r.total, 10) +
		" collected=" + strconv.FormatInt(r.collected, 10) +
		" remaining=" + strconv.FormatInt(r.Remaining(), 10) +
		" people=" + strconv.Itoa(r.people) +
		" perShare=" + strconv.FormatInt(r.PerShare(), 10) +
		" contributors=" + strconv.Itoa(len(r.parts))
}

// Stats returns realm-wide counters.
func Stats() string {
	return "rounds=" + strconv.Itoa(len(rounds)) +
		" settled=" + strconv.Itoa(settledCount) +
		" settledVolumeUgnot=" + strconv.FormatInt(settledVol, 10)
}

func mustRound(id int) *round {
	if id < 1 || id > len(rounds) {
		panic("no such round")
	}
	return rounds[id-1]
}

func sentUgnot() int64 {
	var sum int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != "ugnot" {
			panic("only ugnot accepted")
		}
		sum += c.Amount
	}
	return sum
}

// Render draws the tavern board: all rounds, or one round when path is its id.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 1 || id > len(rounds) {
			return "# MugRound\n\nNo such round. [Back to the board](.)\n"
		}
		return renderRound(rounds[id-1])
	}
	var sb strings.Builder
	sb.WriteString("# 🍻 MugRound — split the bill, escrow does the chasing\n\n")
	sb.WriteString("A host opens a round for a shared bill; everyone chips in to the realm; ")
	sb.WriteString("the instant it's fully funded, the host is paid. Cancel = automatic full refunds.\n\n")
	sb.WriteString("**Rounds:** " + strconv.Itoa(len(rounds)) +
		" · **Settled:** " + strconv.Itoa(settledCount) +
		" · **Paid out:** " + gnot(settledVol) + "\n\n")
	if len(rounds) == 0 {
		sb.WriteString("_No rounds yet. Open the first one:_\n\n")
	} else {
		sb.WriteString("| # | Round | Host | Total | Collected | Share | Status |\n")
		sb.WriteString("|---|-------|------|-------|-----------|-------|--------|\n")
		for _, r := range rounds {
			sb.WriteString("| " + strconv.Itoa(r.id) +
				" | [" + r.title + "](" + strconv.Itoa(r.id) + ")" +
				" | `" + short(string(r.host)) + "`" +
				" | " + gnot(r.total) +
				" | " + gnot(r.collected) +
				" | " + gnot(r.PerShare()) + " × " + strconv.Itoa(r.people) +
				" | " + r.status.String() + " |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("## How to play (testnet Onyx)\n\n")
	sb.WriteString("```\n# open a round: 0.3 GNOT dinner split 3 ways\n")
	sb.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground\" -func CreateRound \\\n")
	sb.WriteString("  -args \"Team dinner\" -args 300000 -args 3 \\\n")
	sb.WriteString("  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n")
	sb.WriteString("  -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n")
	sb.WriteString("# chip in your share\n")
	sb.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/muground\" -func Contribute \\\n")
	sb.WriteString("  -args 1 -send 100000ugnot \\\n")
	sb.WriteString("  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n")
	sb.WriteString("  -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n```\n\n")
	sb.WriteString("Built for the Gnome Tavern hackathon. Testnet only — GNOT here has no monetary value.\n")
	return sb.String()
}

func renderRound(r *round) string {
	var sb strings.Builder
	sb.WriteString("# Round " + strconv.Itoa(r.id) + " — " + r.title + "\n\n")
	sb.WriteString("- **Status:** " + r.status.String() + "\n")
	sb.WriteString("- **Host:** `" + string(r.host) + "`\n")
	sb.WriteString("- **Total:** " + gnot(r.total) + " split " + strconv.Itoa(r.people) +
		" ways (" + gnot(r.PerShare()) + " each)\n")
	sb.WriteString("- **Collected:** " + gnot(r.collected) +
		" · **Remaining:** " + gnot(r.Remaining()) + "\n\n")
	if len(r.parts) > 0 {
		sb.WriteString("## Contributions\n\n")
		for _, p := range r.parts {
			sb.WriteString("- `" + short(string(p.who)) + "` — " + gnot(p.amount) + "\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("[Back to the board](.)\n")
	return sb.String()
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func short(addr string) string {
	if len(addr) <= 13 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}
