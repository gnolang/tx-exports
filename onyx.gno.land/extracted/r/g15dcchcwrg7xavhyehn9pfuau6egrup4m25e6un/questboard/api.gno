package questboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15dcchcwrg7xavhyehn9pfuau6egrup4m25e6un/questkit"
)

// JSON API, for agents and off-chain tools. All user text is JSON-escaped.
// Paths (after "api/"):
//
//	quests             active quests, newest first (max 50)
//	quests/<status>    quests in one status (max 50)
//	quest/<id>         one quest in full
//	adventurer/<addr>  one profile
//	stats              board totals
func renderAPI(parts []string) string {
	if len(parts) == 0 {
		return jsonErr("unknown endpoint")
	}
	switch parts[0] {
	case "quests":
		match := func(q *Quest) bool { return q.Status.IsActive() }
		if len(parts) > 1 && parts[1] != "active" {
			if parts[1] == "all" {
				match = func(q *Quest) bool { return true }
			} else {
				want, ok := questkit.ParseStatus(parts[1])
				if !ok {
					return jsonErr("unknown status")
				}
				match = func(q *Quest) bool { return q.Status == want }
			}
		}
		list := collect(match, 0, 50)
		items := make([]string, 0, len(list))
		for _, q := range list {
			items = append(items, questJSON(q, false))
		}
		return `{"now":` + ts(time.Now()) + `,"quests":[` + strings.Join(items, ",") + `]}`
	case "quest":
		if len(parts) == 2 {
			if id, err := strconv.ParseUint(parts[1], 10, 64); err == nil {
				if q := get(id); q != nil {
					return questJSON(q, true)
				}
			}
		}
		return jsonErr("quest not found")
	case "adventurer":
		if len(parts) == 2 && address(parts[1]).IsValid() {
			return adventurerJSON(address(parts[1]))
		}
		return jsonErr("bad address")
	case "stats":
		return statsJSON()
	}
	return jsonErr("unknown endpoint")
}

func questJSON(q *Quest, full bool) string {
	var b strings.Builder
	b.WriteString(`{"id":` + u64(q.ID))
	b.WriteString(`,"title":` + js(q.Title))
	b.WriteString(`,"status":` + js(q.Status.String()))
	b.WriteString(`,"bounty_ugnot":` + i64(q.Bounty))
	b.WriteString(`,"paid_ugnot":` + i64(q.Paid))
	b.WriteString(`,"tags":[`)
	for i, t := range q.Tags {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(js(t))
	}
	b.WriteString(`],"poster":` + js(q.Poster.String()))
	b.WriteString(`,"created_at":` + ts(q.CreatedAt))
	b.WriteString(`,"deadline":` + ts(q.Deadline))
	b.WriteString(`,"claimant":` + js(q.Claimant.String()))
	if q.Status == questkit.StatusClaimed {
		b.WriteString(`,"claim_expires":` + ts(q.ClaimExpires))
	}
	if full {
		b.WriteString(`,"description":` + js(q.Description))
		b.WriteString(`,"deliverable":` + js(q.Deliverable))
		if !q.SubmittedAt.IsZero() {
			b.WriteString(`,"submitted_at":` + ts(q.SubmittedAt))
			b.WriteString(`,"auto_payout_at":` + ts(q.SubmittedAt.Add(ReviewWindow)))
		}
		b.WriteString(`,"rejections":` + strconv.Itoa(q.Rejections))
		b.WriteString(`,"auto_paid":` + strconv.FormatBool(q.AutoPaid))
		b.WriteString(`,"refunded_ugnot":` + i64(q.Refunded))
		b.WriteString(`,"backers":[`)
		for i, c := range q.Funders {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"addr":` + js(c.Funder.String()) + `,"ugnot":` + i64(c.Amount) + `}`)
		}
		b.WriteString(`],"history":[`)
		for i, e := range q.Log {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"at":` + ts(e.At) + `,"actor":` + js(e.Actor.String()) + `,"action":` + js(e.Action) + `,"note":` + js(e.Note) + `}`)
		}
		b.WriteString(`]`)
	}
	b.WriteString(`}`)
	return b.String()
}

func adventurerJSON(addr address) string {
	a := getAdv(addr)
	if a == nil {
		a = &Adventurer{Addr: addr}
	}
	xp, done, earned, rank := Reputation(addr)
	return `{"addr":` + js(addr.String()) +
		`,"name":` + js(a.Name) +
		`,"bio":` + js(a.Bio) +
		`,"is_agent":` + strconv.FormatBool(a.IsAgent) +
		`,"xp":` + i64(xp) +
		`,"rank":` + js(rank) +
		`,"completed":` + strconv.Itoa(done) +
		`,"earned_ugnot":` + i64(earned) +
		`,"posted":` + strconv.Itoa(a.Posted) +
		`,"backed_ugnot":` + i64(a.Funded) +
		`,"approved":` + strconv.Itoa(a.Approved) +
		`,"rejected":` + strconv.Itoa(a.Rejected) +
		`,"abandoned":` + strconv.Itoa(a.Abandoned) + `}`
}

func statsJSON() string {
	counts := make([]int, 6)
	quests.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if int(q.Status) < len(counts) {
			counts[q.Status]++
		}
		return false
	})
	return `{"quests":` + strconv.Itoa(quests.Size()) +
		`,"open":` + strconv.Itoa(counts[0]) +
		`,"claimed":` + strconv.Itoa(counts[1]) +
		`,"submitted":` + strconv.Itoa(counts[2]) +
		`,"completed":` + strconv.Itoa(counts[3]) +
		`,"cancelled":` + strconv.Itoa(counts[4]) +
		`,"expired":` + strconv.Itoa(counts[5]) +
		`,"escrow_ugnot":` + i64(totalEscrow) +
		`,"paid_ugnot":` + i64(totalPaid) +
		`,"refunded_ugnot":` + i64(totalRefunded) +
		`,"adventurers":` + strconv.Itoa(adventurers.Size()) + `}`
}

func js(s string) string    { return questkit.JSONString(s) }
func i64(n int64) string    { return strconv.FormatInt(n, 10) }
func ts(t time.Time) string { return strconv.FormatInt(t.Unix(), 10) }
func jsonErr(msg string) string {
	return `{"error":` + js(msg) + `}`
}
