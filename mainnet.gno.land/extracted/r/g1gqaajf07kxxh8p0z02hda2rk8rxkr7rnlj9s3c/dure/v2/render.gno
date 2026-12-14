// The pages gnoweb serves. Everything a user needs to judge a circle — who is
// in it, what it costs, who paid, who received, who missed — is rendered from
// chain state here, with no separate backend and no off-chain database.
package dure

import (
	"chain/markdown"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gqaajf07kxxh8p0z02hda2rk8rxkr7rnlj9s3c/durecore"
)

// remote is the RPC endpoint the copy-paste commands point at.
const remote = "https://rpc.onyx.testnets.gno.land:443"

// Gas budgets measured on the Onyx testnet. Deploying a circle stores a few
// kilobytes and costs far more gas than a contribution, so the two differ.
const (
	createGas = "-gas-fee 30000ugnot -gas-wanted 30000000"
	callGas   = "-gas-fee 5000ugnot -gas-wanted 3000000"
)

// Render serves / (the circle index), /circle/<id>, /member/<address> and
// /help. gnoweb calls it for every page under this realm.
func Render(path string) string {
	p := strings.Trim(strings.TrimSpace(path), "/")
	switch {
	case p == "" || p == "index":
		return renderHome()
	case p == "help":
		return renderHelp()
	case strings.HasPrefix(p, "circle/"):
		id, err := strconv.Atoi(p[len("circle/"):])
		if err != nil || id < 1 || id > len(circles) {
			return renderMissing("No circle with that id.")
		}
		return renderCircle(circles[id-1])
	case strings.HasPrefix(p, "member/"):
		raw := strings.TrimSpace(p[len("member/"):])
		if !durecore.IsValidAddress(address(raw)) {
			return renderMissing("That is not a g1 address.")
		}
		return renderMember(address(raw))
	}
	return renderMissing("Nothing here.")
}

// ---------------------------------------------------------------- home

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Dure\n\n")
	b.WriteString("**Rotating savings circles, kept honest on-chain.**\n\n")
	b.WriteString("Every round each member puts in the same amount, and one member takes the whole pot. " +
		"Next round it is the next person's turn, until everyone has had it once. It is the oldest savings " +
		"product there is: 계 in Korea, 頼母子講 in Japan, tanda in Mexico, chit fund in India, susu in the Caribbean.\n\n")
	b.WriteString("What was always hard about it was trust — the circle had to be people who already know each other. " +
		"On Gno.land the circle keeps its own books: who paid, who missed, who received, and when. " +
		"All of it public and permanent, so a stranger can check your record before sitting in a circle with you.\n\n")

	b.WriteString("| Circles | Members | Paid out so far |\n")
	b.WriteString("|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(len(circles)) + " | " + strconv.Itoa(totalSeats()) + " | " + durecore.FormatGnot(TotalMoved()) + " |\n\n")

	b.WriteString("## Circles\n\n")
	if len(circles) == 0 {
		b.WriteString("_No circles yet. The first one is below._\n\n")
	} else {
		b.WriteString("| # | Circle | Members | Per round | Pot | Round | Status |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		for _, c := range circles {
			b.WriteString("| " + strconv.Itoa(c.ID) +
				" | [" + markdown.EscapeInline(c.Name) + "](:circle/" + strconv.Itoa(c.ID) + ")" +
				" | " + strconv.Itoa(len(c.Seats)) +
				" | " + durecore.FormatGnot(c.Amount) +
				" | " + durecore.FormatGnot(durecore.PotFor(c.Amount, len(c.Seats))) +
				" | " + roundCell(c) +
				" | " + statusBadge(c.Status) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(reputationTable())
	b.WriteString(renderStartGuide())
	b.WriteString("\n---\n\n")
	b.WriteString("_Dure is not a bank. It holds the pot only between a contribution and its payout, and it cannot make " +
		"an unpaid member pay: the deadline and the public record are the whole enforcement. Read " +
		"[how a round works](:help) before joining a circle with money you would miss._\n")
	return b.String()
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString("# " + markdown.EscapeInline(c.Name) + "\n\n")
	subtitles := []string{statusBadge(c.Status)}
	if r := roundLabel(c); r != "" {
		subtitles = append(subtitles, r)
	}
	if d := deadlineLabel(c); d != "" {
		subtitles = append(subtitles, d)
	}
	b.WriteString(strings.Join(subtitles, " · ") + "\n\n")

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Contribution | **" + durecore.FormatGnot(c.Amount) + "** per member per round |\n")
	b.WriteString("| Pot per round | **" + durecore.FormatGnot(durecore.PotFor(c.Amount, len(c.Seats))) + "** (" +
		strconv.Itoa(len(c.Seats)) + " members) |\n")
	b.WriteString("| Organizer | `" + c.Organizer.String() + "` |\n")
	b.WriteString("| Round length | " + durecore.HumanDuration(c.RoundSecs) + " |\n")
	b.WriteString("| Created | " + stamp(c.CreatedAt) + " |\n")
	if c.Status == StatusActive {
		b.WriteString("| Receiving this round | [`" + short(c.Seats[durecore.RecipientIndex(c.Round, len(c.Seats))].Addr) + "`](:member/" +
			c.Seats[durecore.RecipientIndex(c.Round, len(c.Seats))].Addr.String() + ") |\n")
	}
	b.WriteString("\n")

	if c.Status == StatusActive {
		b.WriteString("### Round " + strconv.Itoa(c.Round) + " of " + strconv.Itoa(len(c.Seats)) + "\n\n")
		b.WriteString(progressBar(len(c.Payers), len(c.Seats)) + "  " + strconv.Itoa(len(c.Payers)) + " of " +
			strconv.Itoa(len(c.Seats)) + " paid · **" + durecore.FormatGnot(c.Collected) + "** collected\n\n")
	}

	b.WriteString("### Members\n\n")
	b.WriteString("| # | Member | This round | Paid | Missed | Trust |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	for i, s := range c.Seats {
		paidThisRound := "—"
		if durecore.Has(c.Payers, s.Addr) {
			paidThisRound = "✅ paid"
		} else if c.Status == StatusActive {
			paidThisRound = "⏳ waiting"
		} else if c.Status == StatusOpen {
			paidThisRound = "·"
		}
		joinMark := ""
		if !s.Joined {
			joinMark = " (not joined yet)"
		}
		b.WriteString("| " + strconv.Itoa(i+1) +
			" | [`" + short(s.Addr) + "`](:member/" + s.Addr.String() + ")" + joinMark +
			" | " + paidThisRound +
			" | " + strconv.Itoa(s.Paid) +
			" | " + strconv.Itoa(s.Missed) +
			" | " + trustCell(s.Paid, s.Missed) + " |\n")
	}
	b.WriteString("\n")

	b.WriteString("### Payout order\n\n")
	for i, s := range c.Seats {
		when := ""
		if i+1 < c.Round || c.Status == StatusDone {
			when = "✅ received"
		} else if i+1 == c.Round && c.Status == StatusActive {
			when = "**← receiving now**"
		}
		b.WriteString(strconv.Itoa(i+1) + ". [`" + short(s.Addr) + "`](:member/" + s.Addr.String() + ") " + when + "\n")
	}
	b.WriteString("\n")

	if len(c.History) > 0 {
		b.WriteString("### Round history\n\n")
		b.WriteString("| Round | Paid to | Pot | Paid | Missed | Settled |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		for _, r := range c.History {
			missed := "0"
			if len(r.Missed) > 0 {
				missed = "**" + strconv.Itoa(len(r.Missed)) + "**"
			}
			b.WriteString("| " + strconv.Itoa(r.Round) +
				" | [`" + short(r.Recipient) + "`](:member/" + r.Recipient.String() + ")" +
				" | " + durecore.FormatGnot(r.Pot) +
				" | " + strconv.Itoa(r.Payers) +
				" | " + missed +
				" | " + stamp(r.SettledAt) + (onTimeMark(r.OnTime)) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(renderCircleActions(c))
	b.WriteString("\n---\n\n[← all circles](:)\n")
	return b.String()
}

func renderMember(addr address) string {
	var b strings.Builder
	paid, missed, inCircles := Record(addr)
	score := durecore.TrustScore(paid, missed)

	b.WriteString("# " + short(addr) + "\n\n")
	b.WriteString("`" + addr.String() + "`\n\n")
	b.WriteString("| Circles | Rounds paid | Rounds missed | Trust |\n")
	b.WriteString("|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(inCircles) + " | " + strconv.Itoa(paid) + " | " + strconv.Itoa(missed) +
		" | " + trustCell(paid, missed) + " (" + strconv.Itoa(score) + "/1000) |\n\n")

	if inCircles == 0 {
		b.WriteString("_No circles yet. Track record starts with the first round paid._\n")
		return b.String()
	}

	b.WriteString("## Circles\n\n")
	b.WriteString("| # | Circle | Seat | Paid | Missed | Status |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	for _, c := range circles {
		for i, s := range c.Seats {
			if s.Addr != addr {
				continue
			}
			b.WriteString("| " + strconv.Itoa(c.ID) +
				" | [" + markdown.EscapeInline(c.Name) + "](:circle/" + strconv.Itoa(c.ID) + ")" +
				" | " + strconv.Itoa(i+1) + " of " + strconv.Itoa(len(c.Seats)) +
				" | " + strconv.Itoa(s.Paid) +
				" | " + strconv.Itoa(s.Missed) +
				" | " + statusBadge(c.Status) + " |\n")
			break
		}
	}
	b.WriteString("\n## Pots received\n\n")
	received := false
	b.WriteString("| Circle | Round | Pot | Date |\n|---|---|---|---|\n")
	for _, c := range circles {
		for _, r := range c.History {
			if r.Recipient == addr {
				received = true
				b.WriteString("| [" + markdown.EscapeInline(c.Name) + "](:circle/" + strconv.Itoa(c.ID) + ") | " +
					strconv.Itoa(r.Round) + " | " + durecore.FormatGnot(r.Pot) + " | " + stamp(r.SettledAt) + " |\n")
			}
		}
	}
	if !received {
		b.WriteString("| — | — | — | — |\n")
	}

	b.WriteString("\n---\n\n[← all circles](:)\n")
	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	b.WriteString("# How a round works\n\n")
	b.WriteString("1. **Create.** The organizer names the circle, lists the members in payout order, and picks the " +
		"contribution and the round length. The organizer must be one of the members.\n")
	b.WriteString("2. **Join.** Every member calls `Join` themselves. Nobody can sign somebody else up for a " +
		"payment obligation, and the circle cannot start until everyone has joined.\n")
	b.WriteString("3. **Start.** The organizer calls `Start`. Round 1 opens and its deadline is set.\n")
	b.WriteString("4. **Contribute.** Each member sends exactly the contribution with `Contribute` during the round. " +
		"The coins sit at the realm address, not with the organizer.\n")
	b.WriteString("5. **Payout.** When the last member pays, the pot is sent to that round's recipient in the same " +
		"transaction. If somebody has not paid by the deadline, anyone may call `Settle`: the recipient gets what " +
		"was collected, and the missing members are marked in their public record.\n")
	b.WriteString("6. **Repeat** until every seat has received once. The circle then closes for good.\n\n")

	b.WriteString("## What the chain enforces\n\n")
	b.WriteString("| Enforced on-chain | Left to trust |\n|---|---|\n")
	b.WriteString("| The contribution is exactly the agreed amount | Whether a member keeps paying after receiving |\n")
	b.WriteString("| Nobody is paid out of coins that were not contributed | Whether the group picks sensible members |\n")
	b.WriteString("| Payout order is fixed before round 1 | — |\n")
	b.WriteString("| Missed rounds are recorded permanently | — |\n\n")
	b.WriteString("An early recipient can walk away: that is true of every rotating savings circle ever run, and it is " +
		"why the record is public. Join circles where the members have paid every round so far, or where the " +
		"organizer takes the **last** pot rather than the first.\n\n")

	b.WriteString("## Command line\n\n")
	b.WriteString("```sh\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + selfPkgPath() + "\" -func \"CreateCircle\" \\\n")
	b.WriteString("  -args \"Friday savers\" -args \"g1member1,g1member2,g1member3\" -args 2000000 -args 604800 \\\n")
	b.WriteString("  " + createGas + " -chainid " + runtime.ChainID() + " -remote " + remote + " YOUR_KEY\n")
	b.WriteString("```\n\n")
	b.WriteString("Arguments are: name, member addresses in payout order, contribution in ugnot, round length in seconds. " +
		"`2000000` ugnot is 2 GNOT and `604800` seconds is one week.\n\n")

	b.WriteString("A contribution that does not carry exactly the round's amount is rejected: the transaction fails " +
		"and its coins stay with the sender. The circle is untouched.\n\n")
	b.WriteString("## Gas, measured on the testnet\n\n")
	b.WriteString("| Call | gas-wanted | gas-fee |\n|---|---|---|\n")
	b.WriteString("| CreateCircle (stores a few KB) | 30000000 | 30000ugnot |\n")
	b.WriteString("| Join, Start, Settle, Contribute | 3000000 | 5000ugnot |\n\n")

	b.WriteString("## Reading state without a wallet\n\n")
	b.WriteString("```sh\n")
	b.WriteString("gnokey query vm/qrender -data \"" + selfPkgPath() + ":circle/1\" -remote " + remote + "\n")
	b.WriteString("```\n\n")
	b.WriteString("[← all circles](:)\n")
	return b.String()
}

// ---------------------------------------------------------------- pieces

func renderStartGuide() string {
	var b strings.Builder
	b.WriteString("## Start a circle\n\n")
	b.WriteString("Creating one is a single transaction. Members are listed in payout order, and the organizer is " +
		"one of them — usually last, so the person holding the books waits for their money.\n\n")
	b.WriteString("```sh\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + selfPkgPath() + "\" -func \"CreateCircle\" \\\n")
	b.WriteString("  -args \"Friday savers\" -args \"g1youraddress,g1member2,g1member3\" \\\n")
	b.WriteString("  -args 2000000 -args 604800 \\\n")
	b.WriteString("  " + createGas + " -chainid " + runtime.ChainID() + " -remote " + remote + " YOUR_KEY\n")
	b.WriteString("```\n\n")
	b.WriteString("The realm's **Actions** tab (top of this page) builds these calls for you if you connect a wallet " +
		"such as Adena, and the [help page](:help) explains a round end to end.\n\n")
	return b.String()
}

func renderCircleActions(c *Circle) string {
	var b strings.Builder
	b.WriteString("## Actions\n\n")
	switch c.Status {
	case StatusOpen:
		b.WriteString("```sh\n")
		b.WriteString("# join (run with each member's own key)\n")
		b.WriteString("gnokey maketx call -pkgpath \"" + selfPkgPath() + "\" -func \"Join\" -args " + strconv.Itoa(c.ID) + " \\\n")
		b.WriteString("  " + callGas + " -chainid " + runtime.ChainID() + " -remote " + remote + " YOUR_KEY\n\n")
		b.WriteString("# start once everyone has joined (organizer only)\n")
		b.WriteString("gnokey maketx call -pkgpath \"" + selfPkgPath() + "\" -func \"Start\" -args " + strconv.Itoa(c.ID) + " \\\n")
		b.WriteString("  " + callGas + " -chainid " + runtime.ChainID() + " -remote " + remote + " YOUR_KEY\n")
		b.WriteString("```\n")
	case StatusActive:
		b.WriteString("```sh\n")
		b.WriteString("# pay your share of round " + strconv.Itoa(c.Round) + "\n")
		b.WriteString("gnokey maketx call -pkgpath \"" + selfPkgPath() + "\" -func \"Contribute\" -args " + strconv.Itoa(c.ID) + " \\\n")
		b.WriteString("  -send \"" + strconv.FormatInt(c.Amount, 10) + "ugnot\" \\\n")
		b.WriteString("  " + callGas + " -chainid " + runtime.ChainID() + " -remote " + remote + " YOUR_KEY\n\n")
		b.WriteString("# after the deadline, if somebody did not pay (anyone may call)\n")
		b.WriteString("gnokey maketx call -pkgpath \"" + selfPkgPath() + "\" -func \"Settle\" -args " + strconv.Itoa(c.ID) + " \\\n")
		b.WriteString("  " + callGas + " -chainid " + runtime.ChainID() + " -remote " + remote + " YOUR_KEY\n")
		b.WriteString("```\n")
	default:
		b.WriteString("_This circle is closed. The history above is permanent._\n")
	}
	return b.String()
}

func reputationTable() string {
	type row struct {
		addr   address
		paid   int
		missed int
		count  int
	}
	var rows []row
	for _, c := range circles {
		for _, s := range c.Seats {
			found := false
			for i := range rows {
				if rows[i].addr == s.Addr {
					rows[i].paid += s.Paid
					rows[i].missed += s.Missed
					rows[i].count++
					found = true
					break
				}
			}
			if !found {
				rows = append(rows, row{addr: s.Addr, paid: s.Paid, missed: s.Missed, count: 1})
			}
		}
	}
	if len(rows) == 0 {
		return ""
	}

	var b strings.Builder
	b.WriteString("## Member reputation\n\n")
	b.WriteString("Every round paid and missed is counted across all circles. Trust is rounds paid / rounds recorded.\n\n")
	b.WriteString("| Member | Circles | Paid | Missed | Trust |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for _, r := range rows {
		b.WriteString("| [`" + short(r.addr) + "`](:member/" + r.addr.String() + ")" +
			" | " + strconv.Itoa(r.count) +
			" | " + strconv.Itoa(r.paid) +
			" | " + strconv.Itoa(r.missed) +
			" | " + trustCell(r.paid, r.missed) + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}

func renderMissing(msg string) string {
	return "# Not found\n\n" + msg + "\n\n[← all circles](:)\n"
}

func totalSeats() int {
	n := 0
	for _, c := range circles {
		n += len(c.Seats)
	}
	return n
}

func statusBadge(status string) string {
	switch status {
	case StatusOpen:
		return "⚪ joinable"
	case StatusActive:
		return "🟢 running"
	case StatusDone:
		return "✅ finished"
	case StatusCancelled:
		return "🚫 cancelled"
	}
	return status
}

func roundCell(c *Circle) string {
	switch c.Status {
	case StatusOpen:
		return "—"
	case StatusActive:
		return strconv.Itoa(c.Round) + "/" + strconv.Itoa(len(c.Seats))
	case StatusDone:
		return strconv.Itoa(len(c.Seats)) + "/" + strconv.Itoa(len(c.Seats))
	}
	return "—"
}

func roundLabel(c *Circle) string {
	switch c.Status {
	case StatusOpen:
		return "waiting for members to join"
	case StatusActive:
		return "round " + strconv.Itoa(c.Round) + " of " + strconv.Itoa(len(c.Seats))
	case StatusDone:
		return "all rounds paid out"
	case StatusCancelled:
		return "cancelled before start"
	}
	return ""
}

func deadlineLabel(c *Circle) string {
	if c.Status != StatusActive || c.Deadline == 0 {
		return ""
	}
	return durecore.Countdown(c.Deadline, time.Now().Unix())
}

func progressBar(done, total int) string {
	if total <= 0 {
		return ""
	}
	var b strings.Builder
	for i := 0; i < total; i++ {
		if i < done {
			b.WriteString("▰")
		} else {
			b.WriteString("▱")
		}
	}
	return b.String()
}

func trustCell(paid, missed int) string {
	score := durecore.TrustScore(paid, missed)
	return durecore.TrustLabel(score, paid+missed) + " · " + strconv.Itoa(score)
}

func onTimeMark(onTime bool) string {
	if onTime {
		return ""
	}
	return " ⚠️"
}

func short(a address) string {
	return durecore.ShortAddr(a)
}

func stamp(unix int64) string {
	if unix == 0 {
		return "—"
	}
	return time.Unix(unix, 0).UTC().Format("02 Jan 15:04")
}
