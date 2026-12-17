// Package guildhall is a members-only notice board that any realm could
// copy: it lets an address post only once it has earned enough reputation
// on the Quest Board. It imports the shared formula from
// gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1 and reads live numbers from
// gno.land/r/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questboard/v1, so there is no sign-up and no admin list:
// finishing paid quests is the membership card.
package guildhall

import (
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1"
	"gno.land/r/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questboard/v1"
	susers "gno.land/r/sys/users"
)

const realmURL = "/r/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/guildhall/v1"

// Gate is the membership rule: one accepted quest is enough to get in.
var Gate = questrep.Gate{MinScore: 10, MinCompleted: 1}

type Message struct {
	ID     int
	Author address
	Body   string
	Score  int // author's quest score when they posted
	At     time.Time
}

var posts []*Message

// CanPost reports whether an address meets the guild's reputation gate.
func CanPost(addr address) bool {
	return Gate.Allows(questboard.Stats(addr))
}

// Post adds a message to the guild hall. Only members (Gate) may post.
func Post(cur realm, body string) int {
	caller := cur.Previous().Address()
	st := questboard.Stats(caller)
	if !Gate.Allows(st) {
		panic("the guild hall is for proven adventurers: need " + Gate.Explain() +
			ufmt.Sprintf(" (you have score %d, %d completed)", st.Score(), st.Completed))
	}
	body = strings.TrimSpace(body)
	if body == "" || len(body) > 1000 {
		panic("post must be 1-1000 characters")
	}
	p := &Message{ID: len(posts) + 1, Author: caller, Body: body, Score: st.Score(), At: time.Now()}
	posts = append(posts, p)
	return p.ID
}

// Render shows the hall and who can post.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# The Guild Hall\n\n")
	b.WriteString("*Members only. Membership is earned on the [Quest Board](/r/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questboard/v1), not granted.*\n\n")
	b.WriteString(ufmt.Sprintf("**Who can post:** anyone with %s on the Quest Board. ", Gate.Explain()))
	b.WriteString(ufmt.Sprintf("This realm imports `gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1` and reads `questboard.Stats(addr)`, so any DAO, forum or grant realm can gate the same way. [Post](%s$help&func=Post)\n\n", realmURL))
	if len(posts) == 0 {
		b.WriteString("*The hall is quiet. Finish a quest to be the first to speak.*\n")
		return b.String()
	}
	for i := len(posts) - 1; i >= 0; i-- {
		p := posts[i]
		b.WriteString(ufmt.Sprintf("### %s · %s (score %d)\n\n%s\n\n`%s`\n\n---\n\n",
			who(p.Author), questrep.Rank(p.Score), p.Score, p.Body, p.At.UTC().Format("2006-01-02 15:04 UTC")))
	}
	return b.String()
}

func who(a address) string {
	label := a.String()
	if u := susers.ResolveAddress(a); u != nil {
		label = "@" + u.Name()
	}
	return ufmt.Sprintf("[%s](/r/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questboard/v1:u/%s)", label, a.String())
}
