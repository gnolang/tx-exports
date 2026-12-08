// Package questdemo is a minimal quest board that shows how a realm sends
// Bellcote notices. It holds no funds; it exists to demonstrate integration.
//
// When someone claims your quest, you get a notice. When the poster approves
// the work, the claimer gets one. Each notice is one line:
//
//	bell.Post(cross(cur), to, kind, title, link)
//
// If the recipient has not allowed this realm, Post returns an error and the
// quest action still succeeds.
package questdemo

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0"
)

const pagePath = "/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/questdemo/v0"

type Quest struct {
	ID       uint64
	Poster   address
	Title    string
	Claimer  address
	Approved bool
}

var (
	ids    seqid.ID
	quests = avl.NewTree() // seqid binary -> *Quest

	// lastNotice records the result of the most recent Bellcote call, so the
	// demo page can show whether the notice was delivered or refused.
	lastNotice string
)

// PostQuest creates a quest.
func PostQuest(cur realm, title string) uint64 {
	caller := cur.Previous().Address()
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 80 || strings.ContainsAny(title, "\n\r") {
		panic("questdemo: title must be 1-80 chars on one line")
	}
	id := ids.Next()
	quests.Set(id.Binary(), &Quest{ID: uint64(id), Poster: caller, Title: title})
	return uint64(id)
}

// Claim takes an open quest and notifies its poster.
func Claim(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Claimer != "" {
		panic("questdemo: quest already claimed")
	}
	if q.Poster == caller {
		panic("questdemo: you cannot claim your own quest")
	}
	q.Claimer = caller

	_, err := bell.Post(cross(cur), q.Poster, "claim",
		"Your quest #"+strconv.FormatUint(id, 10)+" was claimed",
		pagePath+":"+strconv.FormatUint(id, 10))
	record(err)
}

// Approve marks the work done and notifies the claimer.
func Approve(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Poster != caller {
		panic("questdemo: only the poster can approve")
	}
	if q.Claimer == "" || q.Approved {
		panic("questdemo: nothing to approve")
	}
	q.Approved = true

	_, err := bell.Post(cross(cur), q.Claimer, "approved",
		"Your work on quest #"+strconv.FormatUint(id, 10)+" was approved",
		pagePath+":"+strconv.FormatUint(id, 10))
	record(err)
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Quest demo\n\nA tiny quest board that rings people through [Bellcote](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0).\n\n")
	if path != "" {
		id, err := strconv.ParseUint(path, 10, 64)
		if err == nil {
			if v := quests.Get(seqid.ID(id).Binary()); v != nil {
				q := v.(*Quest)
				b.WriteString(ufmt.Sprintf("## Quest %d\n\n%s\n\nPoster: %s\n\nClaimer: %s\n\nApproved: %t\n",
					q.ID, sanitize.InlineText(q.Title), q.Poster.String(), q.Claimer.String(), q.Approved))
				return b.String()
			}
		}
		return b.String() + "Quest not found.\n"
	}
	b.WriteString("| # | Quest | Status |\n| --- | --- | --- |\n")
	quests.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		status := "open"
		if q.Approved {
			status = "approved"
		} else if q.Claimer != "" {
			status = "claimed"
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s |\n", q.ID, sanitize.TableCell(q.Title), status))
		return false
	})
	if lastNotice != "" {
		b.WriteString("\nLast notice: " + sanitize.InlineText(lastNotice) + "\n")
	}
	return b.String()
}

func mustQuest(id uint64) *Quest {
	v := quests.Get(seqid.ID(id).Binary())
	if v == nil {
		panic("questdemo: quest not found")
	}
	return v.(*Quest)
}

func record(err error) {
	if err != nil {
		lastNotice = "not delivered: " + err.Error()
		return
	}
	lastNotice = "delivered"
}
