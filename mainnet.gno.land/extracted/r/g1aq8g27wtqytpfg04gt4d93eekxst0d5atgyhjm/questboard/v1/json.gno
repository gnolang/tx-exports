package questboard

import (
	"strconv"
	"strings"

	"gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1"
)

// JSON readers for the web app and AI agents (call with gnokey query vm/qeval).

// QuestsJSON lists quests newest first. status "" means all.
func QuestsJSON(status string, offset, limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	var items []string
	i := 0
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if status != "" && q.Status != status {
			return false
		}
		if i >= offset {
			items = append(items, questJSON(q, false))
		}
		i++
		return len(items) >= limit
	})
	return "[" + strings.Join(items, ",") + "]"
}

// QuestJSON returns one quest with its full history.
func QuestJSON(id uint64) string {
	v := quests.Get(idKey(id))
	if v == nil {
		return "null"
	}
	return questJSON(v.(*Quest), true)
}

// ProfileJSON returns an address's reputation.
func ProfileJSON(addr address) string {
	return statsJSON(addr, Stats(addr))
}

// LeaderboardJSON returns the top adventurers.
func LeaderboardJSON(limit int) string {
	var items []string
	for _, r := range leaderboard(limit) {
		items = append(items, statsJSON(r.addr, r.st))
	}
	return "[" + strings.Join(items, ",") + "]"
}

// SummaryJSON returns board totals.
func SummaryJSON() string {
	open := 0
	quests.Iterate("", "", func(_ string, v any) bool {
		if v.(*Quest).Status == StatusOpen {
			open++
		}
		return false
	})
	return "{" + kv("quests", itoa(int64(nextID))) + "," + kv("open", itoa(int64(open))) + "," +
		kv("escrowed", itoa(escrowed)) + "," + kv("paidOut", itoa(paidOut)) + "," +
		kv("feeBps", itoa(feeBps)) + "," + kv("ranked", itoa(int64(countRanked()))) + "}"
}

func statsJSON(a address, st questrep.Stats) string {
	return "{" + kv("address", q(a.String())) + "," + kv("name", q(plainName(a))) + "," +
		kv("score", itoa(int64(st.Score()))) + "," + kv("rank", q(questrep.Rank(st.Score()))) + "," +
		kv("completed", itoa(int64(st.Completed))) + "," + kv("rejected", itoa(int64(st.Rejected))) + "," +
		kv("disputesWon", itoa(int64(st.DisputesWon))) + "," + kv("disputesLost", itoa(int64(st.DisputesLost))) + "," +
		kv("earned", itoa(st.Earned)) + "," + kv("acceptanceRate", itoa(int64(st.AcceptanceRate()))) + "," +
		kv("posted", itoa(int64(st.Posted))) + "," + kv("paid", itoa(st.Paid)) + "," +
		kv("reviewer", strconv.FormatBool(IsReviewer(a))) + "}"
}

func questJSON(qq *Quest, full bool) string {
	f := []string{
		kv("id", itoa(int64(qq.ID))),
		kv("title", q(qq.Title)),
		kv("reward", itoa(qq.Reward)),
		kv("status", q(qq.Status)),
		kv("patron", q(qq.Patron.String())),
		kv("patronName", q(plainName(qq.Patron))),
		kv("adventurer", q(qq.Adventurer.String())),
		kv("proofKind", q(qq.ProofKind)),
		kv("bidding", strconv.FormatBool(qq.Bidding)),
		kv("bids", itoa(int64(len(qq.Bids)))),
		kv("deadline", itoa(qq.Deadline.Unix())),
		kv("createdAt", itoa(qq.CreatedAt.Unix())),
		kv("proof", q(qq.Proof)),
	}
	if qq.Adventurer != "" {
		f = append(f, kv("adventurerName", q(plainName(qq.Adventurer))))
	}
	if full {
		f = append(f, kv("description", q(qq.Description)), kv("rejectReason", q(qq.RejectReason)),
			kv("lastRejected", q(qq.LastRejected.String())), kv("feePaid", itoa(qq.FeePaid)))
		var bids []string
		for _, b := range qq.Bids {
			bids = append(bids, q(b.String()))
		}
		f = append(f, kv("bidders", "["+strings.Join(bids, ",")+"]"))
		var hist []string
		for _, e := range qq.History {
			hist = append(hist, "{"+kv("at", itoa(e.At.Unix()))+","+kv("text", q(e.Text))+"}")
		}
		f = append(f, kv("history", "["+strings.Join(hist, ",")+"]"))
		if d := qq.Dispute; d != nil {
			var revs []string
			for _, r := range d.Reviewers {
				vote := "null"
				if v, ok := d.Votes[r.String()]; ok {
					vote = strconv.FormatBool(v)
				}
				revs = append(revs, "{"+kv("address", q(r.String()))+","+kv("name", q(plainName(r)))+","+kv("vote", vote)+"}")
			}
			f = append(f, kv("dispute", "{"+kv("reviewers", "["+strings.Join(revs, ",")+"]")+","+
				kv("decided", strconv.FormatBool(d.Decided))+","+kv("payOut", strconv.FormatBool(d.PayOut))+"}"))
		}
	}
	return "{" + strings.Join(f, ",") + "}"
}

func kv(k, v string) string { return q(k) + ":" + v }

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// q quotes a string as JSON.
func q(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if r < 0x20 {
				b.WriteString("\\u00")
				b.WriteByte("0123456789abcdef"[r>>4])
				b.WriteByte("0123456789abcdef"[r&0xf])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
