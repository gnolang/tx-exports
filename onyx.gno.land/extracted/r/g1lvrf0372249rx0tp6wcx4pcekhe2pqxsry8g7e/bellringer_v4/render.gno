package bellringer_v4

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellhelper"
)

const (
	upcomingLimit = 15
	recentLimit   = 10
	leaderLimit   = 10
)

// Render shows the live Bell Tower dashboard, or one bell at "bell/<id>".
func Render(path string) string {
	now := time.Now()
	if strings.HasPrefix(path, "bell/") {
		return renderBell(strings.TrimPrefix(path, "bell/"), now)
	}
	return renderTower(now)
}

func renderTower(now time.Time) string {
	balance, reserved, credit, unclaimed := Ledger()
	due, upcoming := splitOpen(now)

	out := "# 🔔 Bell Tower\n\n"
	out += "*An alarm clock for Gno.land realms. Realms schedule bells with a GNOT tip; the first keeper to ring a due bell earns it.*\n\n"
	out += "**" + strconv.Itoa(len(openIDs)) + "** bells waiting · **" + strconv.Itoa(len(due)) + "** due now · **" +
		strconv.Itoa(totalRings) + "** rings so far · **" + bellhelper.GNOT(totalPaid) + "** paid to keepers\n\n"
	out += "Block time: " + clock(now) + "\n\n"

	out += "## 🛎️ Due now: ring these and earn the tip\n\n"
	if len(due) == 0 {
		out += "_Nothing is due. Keepers, stand easy._\n\n"
	} else {
		out += "| Bell | Target · action | Due | Tip |\n|---|---|---|---:|\n"
		for _, bell := range due {
			out += "| " + bellCell(bell) + " | " + targetCell(bell) + " | " + bellhelper.Countdown(bell.DueAt, now) +
				" | " + bellhelper.GNOT(bell.Tip) + " |\n"
		}
		out += "\n"
	}

	out += "## ⏳ Upcoming bells\n\n"
	if len(upcoming) == 0 {
		out += "_No bells scheduled._\n\n"
	} else {
		out += "| Bell | Target · action | Rings | Tip | Repeats |\n|---|---|---|---:|---|\n"
		for i, bell := range upcoming {
			if i >= upcomingLimit {
				out += "| … " + strconv.Itoa(len(upcoming)-upcomingLimit) + " more | | | | |\n"
				break
			}
			out += "| " + bellCell(bell) + " | " + targetCell(bell) + " | " + bellhelper.Countdown(bell.DueAt, now) +
				" | " + bellhelper.GNOT(bell.Tip) + " | " + repeatCell(bell) + " |\n"
		}
		out += "\n"
	}

	out += renderStats()

	out += "## 📜 Recently rung, cancelled or expired\n\n"
	if historyCount == 0 {
		out += "_No bells have been settled yet._\n\n"
	} else {
		out += "| When | Bell | Outcome | Who | Amount |\n|---|---|---|---|---:|\n"
		for _, e := range recentEvents(recentLimit) {
			out += "| " + bellhelper.HumanDuration(now.Sub(e.At)) + " ago | " +
				bellhelper.MarkdownLink("#"+e.BellID+" "+e.Label, towerLink("bell/"+e.BellID)) + " | " + outcome(e.Kind) +
				" | " + whoCell(e.Who) + " | " + amountCell(e.Tip) + " |\n"
		}
		out += "\n"
	}

	out += "## 🏆 Keeper leaderboard\n\n"
	board := Leaderboard()
	if len(board) == 0 {
		out += "_No keeper has rung a bell yet. Be the first: see \"Run your own keeper\" in the README._\n\n"
	} else {
		out += "| # | Keeper | Rings | Tips earned |\n|---:|---|---:|---:|\n"
		for i, k := range board {
			if i >= leaderLimit {
				break
			}
			out += "| " + strconv.Itoa(i+1) + " | `" + k.Keeper.String() + "` | " + strconv.Itoa(k.Rings) +
				" | " + bellhelper.GNOT(k.Earned) + " |\n"
		}
		out += "\n"
	}

	out += "## 💰 Ledger\n\n"
	out += "- Held by the Bell Tower: " + bellhelper.GNOT(balance) + "\n"
	out += "- Reserved for waiting bells: " + bellhelper.GNOT(reserved) + "\n"
	out += "- Realm tip credit (TopUp): " + bellhelper.GNOT(credit) + "\n"
	out += "- Unclaimed stray GNOT (no function can spend it): " + bellhelper.GNOT(unclaimed) + "\n"
	out += "- Expiry grace for new bells: " + bellhelper.HumanDuration(time.Duration(graceSeconds)*time.Second) + "\n\n"

	out += "## How it works\n\n"
	out += "1. A realm calls `ScheduleFromRealm` (or `ScheduleRepeatingFromRealm`) and pays the tip; users can `Schedule` directly or `TopUp` a realm's credit.\n"
	out += "2. Keepers read `DueBellQueue` and call the target action (with its optional argument) once the bell is due.\n"
	out += "3. The action calls `Ring`; the keeper who signed the transaction is paid. Unrung bells can be `Expire`d after the grace window for a refund.\n"
	return out
}

func renderBell(id string, now time.Time) string {
	bell, ok := lookupBell(id)
	if !ok {
		return "# Bell not found\n\nOnly waiting bells and the latest " + strconv.Itoa(SettledKeep) + " settled bells are kept.\n\n" + bellhelper.MarkdownLink("Back to the Bell Tower", towerLink("")) + ""
	}
	out := "# 🔔 Bell #" + bell.ID + ": " + bell.Label + "\n\n"
	out += "- Status: **" + statusAt(bell, now) + "**\n"
	out += "- Target: " + targetCell(bell) + "\n"
	if bell.Status == StatusWaiting {
		out += "- Next due: " + clock(bell.DueAt) + " (" + bellhelper.Countdown(bell.DueAt, now) + ")\n"
	} else {
		out += "- Settled: " + clock(bell.SettledAt) + "\n"
	}
	out += "- Tip per ring: " + bellhelper.GNOT(bell.Tip) + "\n"
	out += "- Repeats: " + repeatCell(bell) + "\n"
	out += "- Rings so far: " + strconv.Itoa(bell.Rings) + "\n"
	if bell.Ringer != "" {
		out += "- Last keeper: `" + bell.Ringer.String() + "`\n"
	}
	if bell.SchedulerPath != "" {
		out += "- Scheduled by realm: " + bell.SchedulerPath + " (credit: " + bellhelper.GNOT(CreditOf(bell.SchedulerPath)) + ")\n"
	} else {
		out += "- Scheduled by: `" + bell.Owner.String() + "`\n"
	}
	if bell.Team {
		out += "- Team test: scheduled by the Bellringer team's own wallet, not counted as real usage\n"
	}
	out += "- Expiry grace: " + bellhelper.HumanDuration(time.Duration(bell.GraceSecs)*time.Second) + " after due\n\n"
	if bell.Status == StatusWaiting && bell.SchedulerPath != "" {
		out += bellhelper.MarkdownLink("Top up this realm's tip credit", bellhelper.CallLink(selfPath, "TopUp", 5000, "realmPath", bell.SchedulerPath)) + " · "
	}
	out += "" + bellhelper.MarkdownLink("Back to the Bell Tower", towerLink("")) + "\n"
	return out
}

// splitOpen returns open bells that are due, then the rest sorted by due time.
func splitOpen(now time.Time) ([]Bell, []Bell) {
	due := []Bell{}
	upcoming := []Bell{}
	for _, id := range openIDs {
		bell, _ := lookupBell(id)
		if !now.Before(bell.DueAt) {
			due = append(due, bell)
		} else {
			upcoming = append(upcoming, bell)
		}
	}
	for i := 1; i < len(upcoming); i++ {
		for j := i; j > 0 && upcoming[j].DueAt.Before(upcoming[j-1].DueAt); j-- {
			upcoming[j], upcoming[j-1] = upcoming[j-1], upcoming[j]
		}
	}
	return due, upcoming
}

func bellCell(bell Bell) string {
	cell := bellhelper.MarkdownLink("#"+bell.ID+" "+bell.Label, towerLink("bell/"+bell.ID))
	if bell.Team {
		cell += " _(team test)_"
	}
	return cell
}

// renderStats shows usage for real users, with the team's own bells apart.
func renderStats() string {
	out := "## 📊 Usage\n\n"
	out += "Network: `" + runtime.ChainID() + "`. Bells created by the deployer's wallet are **Team tests** and are never counted as real users.\n\n"
	out += "| | Real users | Team tests |\n|---|---:|---:|\n"
	out += "| Bells scheduled | " + strconv.Itoa(realStats.Bells) + " | " + strconv.Itoa(teamStats.Bells) + " |\n"
	out += "| Bells rung | " + strconv.Itoa(realStats.Rings) + " | " + strconv.Itoa(teamStats.Rings) + " |\n"
	out += "| On-time rate (≤ " + strconv.FormatInt(OnTimeSeconds, 10) + " s late) | " + onTimeCell(realStats) + " | " + onTimeCell(teamStats) + " |\n"
	out += "| Average delay after due | " + avgDelayCell(realStats) + " | " + avgDelayCell(teamStats) + " |\n"
	out += "| Tips paid to keepers | " + bellhelper.GNOT(realStats.TipsPaid) + " | " + bellhelper.GNOT(teamStats.TipsPaid) + " |\n"
	out += "| Distinct callers (signers) | " + strconv.Itoa(callers.Size()) + " | 1 |\n"
	out += "| Distinct scheduling realms | " + strconv.Itoa(realmsSeen.Size()) + " | — |\n\n"
	return out
}

func onTimeCell(s Stats) string {
	if s.Rings == 0 {
		return "—"
	}
	return strconv.Itoa(s.OnTime*100/s.Rings) + "%"
}

func avgDelayCell(s Stats) string {
	if s.Rings == 0 {
		return "—"
	}
	return strconv.FormatInt(s.DelaySecs/int64(s.Rings), 10) + " s"
}

func targetCell(bell Bell) string {
	name := bell.Target
	if i := strings.LastIndex(name, "/"); i >= 0 {
		name = name[i+1:]
	}
	call := bell.Action + "()"
	if bell.Arg != "" {
		call = bell.Action + "(\"" + bell.Arg + "\")"
	}
	return bellhelper.MarkdownLink(name, strings.TrimPrefix(bell.Target, "gno.land")) + " · `" + call + "`"
}

func repeatCell(bell Bell) string {
	if bell.IntervalSecs == 0 {
		return "once"
	}
	return "every " + bellhelper.HumanDuration(time.Duration(bell.IntervalSecs)*time.Second) +
		" (rung " + strconv.Itoa(bell.Rings) + "×)"
}

func outcome(kind string) string {
	switch kind {
	case StatusRung:
		return "🔔 Rung"
	case StatusCancelled:
		return "↩️ Cancelled, refunded"
	case StatusExpired:
		return "⌛ Expired, refunded"
	case StatusFinished:
		return "🏁 Finished (credit spent)"
	}
	return kind
}

func whoCell(who address) string {
	if who == "" {
		return "—"
	}
	return "`" + bellhelper.ShortAddress(who) + "`"
}

func amountCell(amount int64) string {
	if amount == 0 {
		return "—"
	}
	return bellhelper.GNOT(amount)
}

func clock(t time.Time) string {
	return t.UTC().Format("2006-01-02 15:04:05 UTC")
}

// towerLink is a gnoweb link to a Bell Tower render path.
func towerLink(sub string) string {
	link := strings.TrimPrefix(selfPath, "gno.land")
	if sub != "" {
		link += ":" + sub
	}
	return link
}
