package hush

import (
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// The tests share the realm's state and run in order: group 1 gets five members, poll 1 opens on
// them, a sixth member joins, and the fixtures' proofs vote.

var (
	admin = testutils.TestAddress("admin")
	users = []address{testutils.TestAddress("u0"), testutils.TestAddress("u1"), testutils.TestAddress("u2"),
		testutils.TestAddress("u3"), testutils.TestAddress("u4"), testutils.TestAddress("u5")}
	outsider = testutils.TestAddress("outsider")
)


func vote(cur realm, poll uint64, option int, name string) {
	p := proofs[name]
	Vote(cross(cur), poll, option, p.nullifier, p.points)
}

func TestOpenGroup(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.Equal(t, uint64(1), CreateGroup(cross(cur), "Gnome Tavern", true))
	for i := 0; i < 5; i++ {
		testing.SetRealm(testing.NewUserRealm(users[i]))
		Join(cross(cur), 1, commitments[i])
	}
	uassert.Equal(t, 5, groups[0].tree.Size())
	uassert.Equal(t, snapshotRoot, hex.EncodeToString(groups[0].tree.Root()))
	uassert.Equal(t, strings.Join(commitments[:5], ","), Members(1, 0))
	uassert.Equal(t, strings.Join(commitments[:2], ","), Members(1, 2))

	testing.SetRealm(testing.NewUserRealm(users[0]))
	uassert.AbortsWithMessage(t, cur, "this address has already joined", func() { Join(cross(cur), 1, commitments[5]) })
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "leanimt: leaf already in the tree", func() { Join(cross(cur), 1, commitments[0]) })
	uassert.AbortsWithMessage(t, cur, "commitment must be 32 bytes in hex", func() { Join(cross(cur), 1, "12ab") })
	uassert.AbortsWithMessage(t, cur, "no such group", func() { Join(cross(cur), 9, commitments[5]) })
	uassert.AbortsWithMessage(t, cur, "name is empty", func() { CreateGroup(cross(cur), " ", true) })
	uassert.Equal(t, 5, groups[0].tree.Size())
}

func TestClosedGroup(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.Equal(t, uint64(2), CreateGroup(cross(cur), "Council", false))
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "this group is closed: ask its admin to add you", func() { Join(cross(cur), 2, commitments[0]) })
	uassert.AbortsWithMessage(t, cur, "only the group admin adds members", func() { AddMember(cross(cur), 2, commitments[0]) })
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsWithMessage(t, cur, "the group has no members yet", func() { CreatePoll(cross(cur), 2, "Q?", "a|b", 60) })
	AddMember(cross(cur), 2, commitments[0])
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "only the group admin opens polls in a closed group", func() { CreatePoll(cross(cur), 2, "Q?", "a|b", 60) })
}

func TestCreatePollValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(outsider))
	for _, c := range []struct{ question, options string; minutes int64; msg string }{
		{"", "a|b", 60, "question is empty"},
		{"Q?", "only one", 60, "a poll needs 2 to 10 options, separated by |"},
		{"Q?", "a||b", 60, "option is empty"},
		{"Q?", "a|b", 4, "a poll runs from 5 minutes to 90 days"},
		{"Q?", "a|b", 90*24*60 + 1, "a poll runs from 5 minutes to 90 days"},
		{"two\nlines", "a|b", 60, "question must be one line of printable text"},
		{"bell\x07", "a|b", 60, "question must be one line of printable text"},
		{"spoof\u202e", "a|b", 60, "question must be one line of printable text"},
		{"bad \xff utf-8", "a|b", 60, "question is not valid UTF-8"},
	} {
		uassert.AbortsWithMessage(t, cur, c.msg, func() { CreatePoll(cross(cur), 1, c.question, c.options, c.minutes) })
	}
	uassert.Equal(t, 0, PollCount())
}

func TestVotes(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(outsider)) // anyone may open a poll in an open group
	uassert.Equal(t, uint64(1), CreatePoll(cross(cur), 1, "Ship it on Friday?", "Yes | No | Abstain", 60))
	uassert.Equal(t, snapshotRoot, hex.EncodeToString(polls[0].root))

	testing.SetRealm(testing.NewUserRealm(users[5])) // joins after the poll opened: not in its snapshot
	Join(cross(cur), 1, commitments[5])

	// Votes may come from any address: the proof says who may vote, not the sender.
	testing.SetRealm(testing.NewUserRealm(outsider))
	vote(cur, 1, 0, "alice")
	vote(cur, 1, 1, "bob")
	uassert.AbortsWithMessage(t, cur, "this identity has already voted in this poll", func() { vote(cur, 1, 1, "alice") })
	uassert.AbortsWithMessage(t, cur, "the proof is not valid for this poll and option", func() { vote(cur, 1, 0, "carol") }) // made for option 1
	vote(cur, 1, 1, "carol")
	uassert.AbortsWithMessage(t, cur, "the proof is not valid for this poll and option", func() { vote(cur, 1, 0, "dave_poll2") })
	uassert.AbortsWithMessage(t, cur, "the proof is not valid for this poll and option", func() { vote(cur, 1, 0, "erin_later_root") })
	uassert.AbortsWithMessage(t, cur, "the proof is not valid for this poll and option", func() { vote(cur, 1, 0, "frank_not_in_snapshot") })
	uassert.AbortsWithMessage(t, cur, "no such option", func() { vote(cur, 1, 3, "frank_not_in_snapshot") })
	uassert.AbortsWithMessage(t, cur, "points must be 8 comma-separated 32-byte hex values", func() {
		Vote(cross(cur), 1, 0, proofs["frank_not_in_snapshot"].nullifier, "00")
	})

	json := PollJSON(1)
	uassert.True(t, strings.Contains(json, `"tally":[1,2,0]`), json)
	uassert.True(t, strings.Contains(json, `"members":5`), json)
	uassert.True(t, strings.Contains(json, `"depth":3`), json) // every proof for this poll is made at depth 3
	uassert.True(t, strings.Contains(json, `"options":["Yes","No","Abstain"]`), json)
	uassert.True(t, strings.Contains(GroupJSON(1), `"members":6`), GroupJSON(1))

	page := Render("poll/1")
	uassert.True(t, strings.Contains(page, "| No | 2 |"), page)
	uassert.True(t, strings.Contains(page, "3 of 5 members have voted"), page)
}

func TestPollCloses(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(outsider))
	id := CreatePoll(cross(cur), 1, "Quick one?", "a|b", 5)
	testing.SkipHeights(61) // 61 blocks of 5 s: past 5 minutes
	uassert.AbortsWithMessage(t, cur, "the poll is closed", func() { vote(cur, id, 0, "alice") })
	uassert.True(t, strings.Contains(PollJSON(id), `"open":false`), PollJSON(id))
}

func TestRender(t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "Ship it on Friday?"), home)
	uassert.True(t, strings.Contains(home, "Gnome Tavern"), home)
	uassert.True(t, strings.Contains(Render("group/1"), "6 members"), Render("group/1"))
	uassert.True(t, strings.Contains(Render("poll/99"), "Not found"), Render("poll/99"))
	uassert.Equal(t, `\[x\]\(javascript:1\)`, escape("[x](javascript:1)"))
	uassert.Equal(t, "see https:&#47;&#47;www&#46;example.com", escape("see https://www.example.com"))
}
