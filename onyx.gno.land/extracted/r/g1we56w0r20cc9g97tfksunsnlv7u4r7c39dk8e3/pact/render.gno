package pact

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

const (
	renderBase      = "/r/g1we56w0r20cc9g97tfksunsnlv7u4r7c39dk8e3/pact"
	maxRecentRender = 50
)

// Render renders the pact realm for gnoweb.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}

	parts := strings.Split(path, "/")
	if len(parts) == 2 {
		switch parts[0] {
		case "pact":
			id, err := strconv.ParseUint(parts[1], 10, 64)
			if err != nil {
				return "404"
			}
			return renderPact(id)
		case "user":
			return renderUser(parts[1])
		}
	}
	return "404"
}

func renderHome() string {
	out := "# 🔥 Ember Pact\n\n"
	out += "Stake your habits. Keep your streak. Lose your stake.\n\n"
	out += "## Pool & Stats\n\n"
	out += ufmt.Sprintf("- Community pool: **%d ugnot**\n", pool)
	out += ufmt.Sprintf("- Total pacts: **%d**\n", counter)
	out += ufmt.Sprintf("- Active: **%d** | Pending: **%d** | Completed: **%d** | Failed: **%d**\n", activeCount, pendingCount, completedCount, failedCount)
	out += ufmt.Sprintf("- Currently staked: **%d ugnot**\n", totalStaked)
	pausedStr := "no"
	if Paused() {
		pausedStr = "yes"
	}
	out += "- Paused: **" + pausedStr + "**\n\n"

	out += "## How it works\n\n"
	out += "1. **Create** a pact with a buddy and stake 1–1000 GNOT.\n"
	out += "2. **Buddy accepts**; the pact starts today.\n"
	out += "3. **Check in once per day** during the pact window.\n"
	out += "4. **Complete** all days and get your stake back plus a pool bonus. Miss a day: your stake funds the community pool.\n"
	out += "5. **Buddy watchdog**: your buddy can dispute one check-in from today or yesterday.\n\n"

	out += "### Create a pact\n\n"
	out += "```\n"
	out += "gnokey maketx call -pkgpath gno.land/r/g1we56w0r20cc9g97tfksunsnlv7u4r7c39dk8e3/pact -func CreatePact -args \"meditate\" -args 30 -args g1...buddy -send 1000000ugnot -gas-fee 1000000ugnot -gas-wanted 5000000 ...\n"
	out += "```\n\n"
	out += ufmt.Sprintf("Or open the [CreatePact help action](%s$help&func=CreatePact).\n\n", renderBase)

	out += "## Longest streaks\n\n"
	out += renderLeaderboard()
	out += "\n## Recent pacts\n\n"
	out += renderRecent(10)
	out += "\n"

	return out
}

type streakRow struct {
	id      uint64
	longest int
}

func renderLeaderboard() string {
	if counter == 0 {
		return "_No pacts yet._\n"
	}

	start := uint64(1)
	if counter > 200 {
		start = counter - 199
	}

	rows := []streakRow{}
	for id := start; id <= counter; id++ {
		p := pacts[id]
		if p == nil || p.Tracker == nil {
			continue
		}
		longest := p.Tracker.Longest()
		if longest == 0 {
			continue
		}
		rows = append(rows, streakRow{id: id, longest: longest})
	}

	top := []streakRow{}
	for _, r := range rows {
		pos := len(top)
		for i := 0; i < len(top); i++ {
			if r.longest > top[i].longest || (r.longest == top[i].longest && r.id < top[i].id) {
				pos = i
				break
			}
		}
		top = append(top, r)
		for i := len(top) - 1; i > pos; i-- {
			top[i] = top[i-1]
		}
		top[pos] = r
		if len(top) > 5 {
			top = top[:5]
		}
	}

	if len(top) == 0 {
		return "_No checked-in streaks yet._\n"
	}

	out := "| Pact | Longest streak | Owner |\n"
	out += "|---|---|---|\n"
	for _, r := range top {
		p := pacts[r.id]
		out += ufmt.Sprintf("| [#%d](%s:pact/%d) | %d days | %s |\n", r.id, renderBase, r.id, r.longest, shortAddr(p.Owner))
	}
	return out
}

func renderRecent(limit int) string {
	if counter == 0 {
		return "_No pacts yet._\n"
	}
	if limit <= 0 {
		limit = 10
	}
	if limit > maxRecentRender {
		limit = maxRecentRender
	}

	start := uint64(1)
	if counter > uint64(limit) {
		start = counter - uint64(limit) + 1
	}

	out := ""
	for id := start; id <= counter; id++ {
		p := pacts[id]
		if p != nil {
			out += renderPactRow(p)
		}
	}
	return out
}

func renderPactRow(p *Pact) string {
	return ufmt.Sprintf(
		"- [#%d](%s:pact/%d) **%s** — %s — %s — stake %d ugnot\n",
		p.ID, renderBase, p.ID, mdInline(p.Habit), statusBadge(p.Status), shortAddr(p.Owner), p.Stake,
	)
}

func renderPact(id uint64) string {
	p := pacts[id]
	if p == nil {
		return "404"
	}

	out := ufmt.Sprintf("# Pact #%d\n\n", p.ID)
	out += ufmt.Sprintf("**Status:** %s\n\n", statusBadge(p.Status))
	out += ufmt.Sprintf("**Habit:** %s\n\n", mdInline(p.Habit))
	out += ufmt.Sprintf("**Owner:** [%s](%s:user/%s)  \n", shortAddr(p.Owner), renderBase, p.Owner.String())
	out += ufmt.Sprintf("**Buddy:** [%s](%s:user/%s)\n\n", shortAddr(p.Buddy), renderBase, p.Buddy.String())
	out += ufmt.Sprintf("**Stake:** %d ugnot  \n**Duration:** %d days  \n**Created day:** %d\n\n", p.Stake, p.DurationDays, p.CreatedDay)

	if p.Status == StatusActive || p.Status == StatusCompleted || p.Status == StatusFailed {
		out += renderProgress(p)
		out += renderDayGrid(p)
		out += "\n"
		out += renderNotes(p)
		out += "\n"
	}

	if p.Status == StatusPending {
		out += "_Waiting for buddy to accept._\n\n"
	}
	if p.Status == StatusCancelled {
		out += "_Cancelled; stake refunded to owner._\n\n"
	}

	out += renderActions(p)
	return out
}

func renderProgress(p *Pact) string {
	total := p.DurationDays
	checked := 0
	if p.Tracker != nil {
		for day := p.StartDay; day < p.EndDay; day++ {
			if p.Tracker.HasCheckedIn(day) {
				checked++
			}
		}
	}

	filled := 0
	if total > 0 {
		filled = checked * 20 / total
		if filled > 20 {
			filled = 20
		}
	}

	bar := strings.Repeat("▰", filled) + strings.Repeat("▱", 20-filled)
	return ufmt.Sprintf("**Progress:** %s %d/%d days\n", bar, checked, total)
}

func renderDayGrid(p *Pact) string {
	if p.Tracker == nil || p.DurationDays == 0 {
		return ""
	}

	today := currentDay()
	out := "**Days:** "
	for day := p.StartDay; day < p.EndDay; day++ {
		if p.Tracker.HasCheckedIn(day) {
			out += "✅"
		} else if day < today {
			out += "❌"
		} else {
			out += "⬜"
		}
	}
	return out + "\n"
}

func renderNotes(p *Pact) string {
	if len(p.Notes) == 0 {
		return ""
	}

	out := "**Notes:**\n\n"
	for day := p.StartDay; day < p.EndDay; day++ {
		note, ok := p.Notes[day]
		if !ok {
			continue
		}
		shown := note
		if shown == "" {
			shown = "(no note)"
		}
		out += ufmt.Sprintf("- Day %d: %s\n", day-p.StartDay+1, mdInline(shown))
	}
	return out
}

func renderActions(p *Pact) string {
	out := "## Actions\n\n"
	switch p.Status {
	case StatusPending:
		out += actionLink("Accept pact", "AcceptPact", p.ID) + " · "
		out += actionLink("Cancel & refund", "CancelPact", p.ID) + "\n\n"
	case StatusActive:
		today := currentDay()
		out += actionLink("Check in today", "CheckIn", p.ID) + " · "
		out += actionLinkDay("Dispute today", "Dispute", p.ID, today) + " · "
		out += actionLinkDay("Dispute yesterday", "Dispute", p.ID, today-1) + " · "
		out += actionLink("Settle", "Settle", p.ID) + "\n\n"
	case StatusCompleted, StatusFailed, StatusCancelled:
		out += "_No actions available._\n\n"
	}

	out += ufmt.Sprintf("Direct calls: `CheckIn(%d, \"note\")`, `Dispute(%d, day)`, `Settle(%d)`.\n", p.ID, p.ID, p.ID)
	return out
}

func renderUser(addrStr string) string {
	addr := address(addrStr)
	if !addr.IsValid() {
		return "404"
	}

	ids := userPacts[addr]
	out := ufmt.Sprintf("# User %s\n\n", shortAddr(addr))
	out += ufmt.Sprintf("Full address: `%s`\n\n", addr.String())

	if len(ids) == 0 {
		return out + "_No pacts yet._\n"
	}

	start := 0
	if len(ids) > 50 {
		start = len(ids) - 50
	}

	out += "## Pacts\n\n"
	for i := start; i < len(ids); i++ {
		p := pacts[ids[i]]
		if p == nil {
			continue
		}
		role := "owner"
		if p.Buddy == addr && p.Owner != addr {
			role = "buddy"
		}
		out += ufmt.Sprintf(
			"- [#%d](%s:pact/%d) **%s** — %s — as %s\n",
			p.ID, renderBase, p.ID, mdInline(p.Habit), statusBadge(p.Status), role,
		)
	}
	return out
}

func statusBadge(s Status) string {
	switch s {
	case StatusPending:
		return "🟡 Pending"
	case StatusActive:
		return "🟢 Active"
	case StatusCompleted:
		return "🏆 Completed"
	case StatusFailed:
		return "💥 Failed"
	case StatusCancelled:
		return "⚪ Cancelled"
	default:
		return "Unknown"
	}
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-6:]
}

func actionLink(label, funcName string, id uint64) string {
	return ufmt.Sprintf("[%s](%s$help&func=%s&id=%d)", label, renderBase, funcName, id)
}

func actionLinkDay(label, funcName string, id uint64, day int64) string {
	return ufmt.Sprintf("[%s](%s$help&func=%s&id=%d&day=%d)", label, renderBase, funcName, id, day)
}

func mdInline(s string) string {
	out := ""
	for _, r := range s {
		switch r {
		case '\\', 0x60, '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|', '>':
			out += "\\" + string(r)
		case '\n', '\r', '\t':
			out += " "
		default:
			out += string(r)
		}
	}
	return out
}
