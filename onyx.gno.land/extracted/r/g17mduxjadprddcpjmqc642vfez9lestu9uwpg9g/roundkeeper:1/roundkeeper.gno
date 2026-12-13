// Package roundkeeper is "RoundKeeper": buy-a-round group tabs that live
// entirely in a Gno realm.
//
// A host opens a round with a GNOT goal and a deadline ("pizza night for the
// tavern, 20 GNOT by Friday"). Anyone can chip in. The realm itself escrows
// every coin:
//   - goal reached  -> the host claims the whole pot, exactly once;
//   - deadline passes under goal, or the host cancels -> every contributor
//     pulls their own chip back, exactly once.
// No admin, no fee, no upgrade path: the deployer cannot touch escrowed
// funds. The only ways money moves are Claim and Refund below, and both are
// guarded by the round's recorded state.
package roundkeeper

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

const (
	denom          = "ugnot"
	maxTitleLen    = 80
	minGoal        = 1000 // 0.001 GNOT
	maxHours       = 24 * 90
	statusOpen     = "open"
	statusFunded   = "funded"
	statusClaimed  = "claimed"
	statusExpired  = "expired"
	statusCanceled = "canceled"
)

type Round struct {
	ID        int
	Host      address
	Title     string
	Goal      int64 // ugnot
	Collected int64 // ugnot currently escrowed for this round
	Deadline  time.Time
	Claimed   bool
	Canceled  bool
	// contributor address string -> ugnot chipped (still escrowed)
	Chips avl.Tree
	// contributor addresses in first-chip order, for Render
	Chippers []string
}

var (
	rounds       []*Round
	totalChipped int64 // lifetime ugnot chipped in
	totalClaimed int64 // lifetime ugnot paid to hosts
)

// OpenRound starts a new tab. The caller is the host. Returns the round id.
func OpenRound(cur realm, title string, goalUgnot int64, durationHours int64) int {
	host := cur.Previous().Address()
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen {
		panic("title must be 1-80 characters")
	}
	if goalUgnot < minGoal {
		panic("goal too small (min 1000ugnot)")
	}
	if durationHours < 1 || durationHours > maxHours {
		panic("duration must be 1 hour to 90 days")
	}
	r := &Round{
		ID:       len(rounds) + 1,
		Host:     host,
		Title:    title,
		Goal:     goalUgnot,
		Deadline: time.Now().Add(time.Duration(durationHours) * time.Hour),
	}
	rounds = append(rounds, r)
	return r.ID
}

// ChipIn adds the attached ugnot to a round's escrow. Payable: send coins
// with the call, e.g. -send 5000000ugnot for 5 GNOT.
func ChipIn(cur realm, id int) {
	// unsafe.OriginSend() only describes coins that really landed here when
	// the caller is a plain user call; reject intermediate realms so a
	// phantom payment can never inflate a round.
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	r := mustRound(id)
	if r.Canceled || r.Claimed {
		panic("round is closed")
	}
	if time.Now().After(r.Deadline) {
		panic("round deadline has passed")
	}
	amount := sentUgnot()
	if amount <= 0 {
		panic("chip in some ugnot with -send")
	}
	caller := cur.Previous().Address().String()
	prev := r.Chips.Get(caller)
	if prev == nil {
		r.Chippers = append(r.Chippers, caller)
		r.Chips.Set(caller, amount)
	} else {
		r.Chips.Set(caller, prev.(int64)+amount)
	}
	r.Collected += amount
	totalChipped += amount
}

// Claim pays the whole pot to the host. Host only, goal must be reached,
// exactly once.
func Claim(cur realm, id int) {
	r := mustRound(id)
	if cur.Previous().Address() != r.Host {
		panic("only the host can claim")
	}
	if r.Canceled {
		panic("round was canceled")
	}
	if r.Claimed {
		panic("already claimed")
	}
	if r.Collected < r.Goal {
		panic("goal not reached yet")
	}
	pot := r.Collected
	r.Claimed = true
	r.Collected = 0
	totalClaimed += pot
	send(cur, r.Host, pot)
}

// Cancel closes an unfunded round early. Host only. Contributors can then
// Refund immediately instead of waiting for the deadline.
func Cancel(cur realm, id int) {
	r := mustRound(id)
	if cur.Previous().Address() != r.Host {
		panic("only the host can cancel")
	}
	if r.Claimed {
		panic("already claimed")
	}
	if r.Collected >= r.Goal {
		panic("goal reached: claim instead of canceling")
	}
	r.Canceled = true
}

// Refund returns the caller's own chip. Allowed when the round was canceled
// or the deadline passed without reaching the goal. Exactly once per chip.
func Refund(cur realm, id int) {
	r := mustRound(id)
	if r.Claimed {
		panic("round was claimed by the host")
	}
	if !r.Canceled && time.Now().Before(r.Deadline) {
		panic("round is still open")
	}
	if !r.Canceled && r.Collected >= r.Goal {
		panic("goal was reached: host claims, no refunds")
	}
	caller := cur.Previous().Address()
	v := r.Chips.Get(caller.String())
	if v == nil || v.(int64) <= 0 {
		panic("nothing to refund")
	}
	amount := v.(int64)
	r.Chips.Set(caller.String(), int64(0))
	r.Collected -= amount
	send(cur, caller, amount)
}

// Status reports a round's derived status.
func Status(id int) string {
	return statusOf(mustRound(id))
}

// RoundCount is the number of rounds ever opened.
func RoundCount() int { return len(rounds) }

// Totals returns lifetime (chipped, claimed) ugnot.
func Totals() (int64, int64) { return totalChipped, totalClaimed }

func statusOf(r *Round) string {
	switch {
	case r.Claimed:
		return statusClaimed
	case r.Canceled:
		return statusCanceled
	case r.Collected >= r.Goal:
		return statusFunded
	case time.Now().After(r.Deadline):
		return statusExpired
	default:
		return statusOpen
	}
}

func mustRound(id int) *Round {
	if id < 1 || id > len(rounds) {
		panic("no such round")
	}
	return rounds[id-1]
}

func sentUgnot() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != denom {
			panic("only ugnot accepted")
		}
		total += c.Amount
	}
	return total
}

func send(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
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

func progressBar(r *Round) string {
	const width = 20
	filled := int64(0)
	if r.Goal > 0 {
		filled = r.Collected * width / r.Goal
	}
	if filled > width {
		filled = width
	}
	return "[" + strings.Repeat("#", int(filled)) + strings.Repeat("-", width-int(filled)) + "]"
}

// Render is the gnoweb page: "" lists rounds, "<id>" shows one round.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 1 || id > len(rounds) {
			return "# RoundKeeper\n\nNo such round. [All rounds](/r/g17mduxjadprddcpjmqc642vfez9lestu9uwpg9g/roundkeeper)\n"
		}
		return renderRound(rounds[id-1])
	}
	var b strings.Builder
	b.WriteString("# 🍻 RoundKeeper\n\n")
	b.WriteString("Buy-a-round group tabs, escrowed by the realm itself. ")
	b.WriteString("A host opens a round with a GNOT goal and a deadline; friends chip in; ")
	b.WriteString("goal reached, the host claims the pot — missed or canceled, everyone pulls their chip back. ")
	b.WriteString("No admin, no fee, no way for anyone to touch escrowed funds outside those two paths.\n\n")
	b.WriteString(ufmt.Sprintf("**%d rounds opened · %s chipped in · %s claimed by hosts**\n\n",
		len(rounds), gnot(totalChipped), gnot(totalClaimed)))
	if len(rounds) == 0 {
		b.WriteString("_No rounds yet. Open the first one with `OpenRound(title, goalUgnot, durationHours)`._\n")
	}
	for i := len(rounds) - 1; i >= 0; i-- {
		r := rounds[i]
		b.WriteString(ufmt.Sprintf("## #%d %s — %s\n\n", r.ID, r.Title, statusOf(r)))
		b.WriteString(ufmt.Sprintf("%s **%s / %s** · host `%s` · deadline %s · %d chippers · [details](%d)\n\n",
			progressBar(r), gnot(r.Collected), gnot(r.Goal), r.Host.String(),
			r.Deadline.Format("2006-01-02 15:04 UTC"), len(r.Chippers), r.ID))
	}
	b.WriteString("---\n\n### Play with gnokey (Onyx testnet)\n\n")
	b.WriteString("```\n# open a round: 20 GNOT goal, 72 hours\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g17mduxjadprddcpjmqc642vfez9lestu9uwpg9g/roundkeeper\" -func OpenRound -args \"Pizza night\" -args 20000000 -args 72 -gas-fee 100000ugnot -gas-wanted 3000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n")
	b.WriteString("# chip in 5 GNOT to round 1\ngnokey maketx call -pkgpath \"gno.land/r/g17mduxjadprddcpjmqc642vfez9lestu9uwpg9g/roundkeeper\" -func ChipIn -args 1 -send 5000000ugnot -gas-fee 100000ugnot -gas-wanted 3000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n")
	return b.String()
}

func renderRound(r *Round) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Round #%d — %s\n\n", r.ID, r.Title))
	b.WriteString(ufmt.Sprintf("- Status: **%s**\n- Host: `%s`\n- Pot: %s **%s / %s**\n- Deadline: %s\n\n",
		statusOf(r), r.Host.String(), progressBar(r), gnot(r.Collected), gnot(r.Goal),
		r.Deadline.Format("2006-01-02 15:04 UTC")))
	b.WriteString("## Chippers\n\n")
	if len(r.Chippers) == 0 {
		b.WriteString("_Nobody has chipped in yet._\n")
	}
	for _, c := range r.Chippers {
		v := r.Chips.Get(c)
		b.WriteString(ufmt.Sprintf("- `%s` — %s\n", c, gnot(v.(int64))))
	}
	b.WriteString("\n[All rounds](/r/g17mduxjadprddcpjmqc642vfez9lestu9uwpg9g/roundkeeper)\n")
	return b.String()
}
