package pact

import (
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// GetPactJSON returns a single pact as JSON, or null if it does not exist.
func GetPactJSON(id uint64) string {
	p := pacts[id]
	if p == nil {
		return "null"
	}
	return pactJSON(p)
}

// ListPactsJSON returns a paginated JSON array of pacts.
func ListPactsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = 20
	}
	if limit > 100 {
		limit = 100
	}
	if counter == 0 {
		return "[]"
	}
	if uint64(offset) >= counter {
		return "[]"
	}

	out := "["
	first := true
	count := 0
	id := uint64(offset) + 1
	for id <= counter && count < limit {
		p := pacts[id]
		if p != nil {
			if !first {
				out += ","
			}
			out += pactJSON(p)
			first = false
			count++
		}
		id++
	}
	out += "]"
	return out
}

// UserPactsJSON returns up to the 100 most recent pacts involving addr.
func UserPactsJSON(addr address) string {
	ids := userPacts[addr]
	if len(ids) == 0 {
		return "[]"
	}

	start := 0
	if len(ids) > 100 {
		start = len(ids) - 100
	}

	out := "["
	first := true
	for i := start; i < len(ids); i++ {
		p := pacts[ids[i]]
		if p == nil {
			continue
		}
		if !first {
			out += ","
		}
		out += pactJSON(p)
		first = false
	}
	out += "]"
	return out
}

// StatsJSON returns realm accounting statistics.
func StatsJSON() string {
	pausedStr := "false"
	if Paused() {
		pausedStr = "true"
	}
	return ufmt.Sprintf(
		"{\"pool\":%d,\"totalPacts\":%d,\"active\":%d,\"pending\":%d,\"completed\":%d,\"failed\":%d,\"cancelled\":%d,\"totalStaked\":%d,\"paused\":%s}",
		pool, counter, activeCount, pendingCount, completedCount, failedCount, cancelledCount, totalStaked, pausedStr,
	)
}

func pactJSON(p *Pact) string {
	now := time.Now().Unix()
	currentStreak := 0
	longestStreak := 0
	checkIns := 0
	if p.Tracker != nil {
		currentStreak = p.Tracker.Current(now)
		longestStreak = p.Tracker.Longest()
		checkIns = p.Tracker.Total()
	}

	out := "{"
	out += "\"id\":" + ufmt.Sprintf("%d", p.ID)
	out += ",\"owner\":\"" + escapeJSON(p.Owner.String()) + "\""
	out += ",\"buddy\":\"" + escapeJSON(p.Buddy.String()) + "\""
	out += ",\"habit\":\"" + escapeJSON(p.Habit) + "\""
	out += ",\"durationDays\":" + ufmt.Sprintf("%d", p.DurationDays)
	out += ",\"stake\":" + ufmt.Sprintf("%d", p.Stake)
	out += ",\"startDay\":" + ufmt.Sprintf("%d", p.StartDay)
	out += ",\"endDay\":" + ufmt.Sprintf("%d", p.EndDay)
	out += ",\"createdDay\":" + ufmt.Sprintf("%d", p.CreatedDay)
	out += ",\"status\":\"" + p.Status.String() + "\""
	out += ",\"disputes\":" + ufmt.Sprintf("%d", p.Disputes)
	out += ",\"currentStreak\":" + ufmt.Sprintf("%d", currentStreak)
	out += ",\"longestStreak\":" + ufmt.Sprintf("%d", longestStreak)
	out += ",\"checkIns\":" + ufmt.Sprintf("%d", checkIns)
	out += ",\"notes\":[" + notesJSON(p) + "]"
	out += "}"
	return out
}

func notesJSON(p *Pact) string {
	if p.Tracker == nil || p.DurationDays == 0 {
		return ""
	}

	out := ""
	first := true
	for day := p.StartDay; day < p.EndDay; day++ {
		note, ok := p.Notes[day]
		if !ok {
			continue
		}
		if !first {
			out += ","
		}
		out += "{\"day\":" + ufmt.Sprintf("%d", day)
		out += ",\"index\":" + ufmt.Sprintf("%d", day-p.StartDay+1)
		out += ",\"note\":\"" + escapeJSON(note) + "\"}"
		first = false
	}
	return out
}

func escapeJSON(s string) string {
	out := ""
	for _, r := range s {
		switch r {
		case '"':
			out += "\\\""
		case '\\':
			out += "\\\\"
		case '\n':
			out += "\\n"
		case '\r':
			out += "\\r"
		case '\t':
			out += "\\t"
		default:
			if r < 32 {
				out += ufmt.Sprintf("\\u%04x", r)
			} else {
				out += string(r)
			}
		}
	}
	return out
}
