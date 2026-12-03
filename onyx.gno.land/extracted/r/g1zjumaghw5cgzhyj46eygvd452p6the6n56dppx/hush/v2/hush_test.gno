package hush

import (
	"encoding/hex"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// The tests share the realm's state and run in order: group 1 gets five members, poll 1 opens on
// them, a sixth member joins, and the fixtures' proofs vote. Then poll 3 is set to start later in
// group 3: three members join before it starts and a fourth after.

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
	uassert.AbortsWithMessage(t, cur, "the group has no members yet: start the poll later, once they have joined", func() { CreatePoll(cross(cur), 2, "Q?", "a|b", 0, 60) })
	AddMember(cross(cur), 2, commitments[0])
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "only the group admin opens polls in a closed group", func() { CreatePoll(cross(cur), 2, "Q?", "a|b", 0, 60) })
}

func TestCreatePollValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(outsider))
	for _, c := range []struct {
		question, options string
		startsIn, minutes int64
		msg               string
	}{
		{"", "a|b", 0, 60, "question is empty"},
		{"Q?", "only one", 0, 60, "a poll needs 2 to 10 options, separated by |"},
		{"Q?", "a||b", 0, 60, "option is empty"},
		{"Q?", "a|b", 0, 4, "a poll runs from 5 minutes to 90 days"},
		{"Q?", "a|b", 0, 90*24*60 + 1, "a poll runs from 5 minutes to 90 days"},
		{"Q?", "a|b", 0, 1 << 62, "a poll runs from 5 minutes to 90 days"},
		{"Q?", "a|b", -1, 60, "a poll starts now (0) or within 90 days"},
		{"Q?", "a|b", 90*24*60 + 1, 60, "a poll starts now (0) or within 90 days"},
		{"two\nlines", "a|b", 0, 60, "question must be one line of printable text"},
		{"bell\x07", "a|b", 0, 60, "question must be one line of printable text"},
		{"spoof\u202e", "a|b", 0, 60, "question must be one line of printable text"},
		{"bad \xff utf-8", "a|b", 0, 60, "question is not valid UTF-8"},
	} {
		uassert.AbortsWithMessage(t, cur, c.msg, func() { CreatePoll(cross(cur), 1, c.question, c.options, c.startsIn, c.minutes) })
	}
	uassert.Equal(t, 0, PollCount())
}

func TestVotes(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(outsider)) // anyone may open a poll in an open group
	uassert.Equal(t, uint64(1), CreatePoll(cross(cur), 1, "Ship it on Friday?", "Yes | No | Abstain", 0, 60))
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
	uassert.True(t, strings.Contains(page, "For the 5 members who had joined when it started. Open until "), page)
}

func TestPollCloses(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(outsider))
	id := CreatePoll(cross(cur), 1, "Quick one?", "a|b", 0, 5)
	testing.SkipHeights(61) // 61 blocks of 5 s: past 5 minutes
	uassert.AbortsWithMessage(t, cur, "the poll is closed", func() { vote(cur, id, 0, "alice") })
	uassert.True(t, strings.Contains(PollJSON(id), `"open":false`), PollJSON(id))
}

func TestScheduledPoll(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.Equal(t, uint64(3), CreateGroup(cross(cur), "Later", true))
	uassert.AbortsWithMessage(t, cur, "the group has no members yet: start the poll later, once they have joined",
		func() { CreatePoll(cross(cur), 3, "Q?", "a|b", 0, 60) })
	uassert.Equal(t, uint64(3), CreatePoll(cross(cur), 3, "Pizza or tacos?", "Pizza|Tacos", 60, 60))
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(users[i]))
		Join(cross(cur), 3, commitments[i])
	}
	json := PollJSON(3)
	uassert.True(t, strings.Contains(json, `"root":"","members":3,"depth":0`), json)
	uassert.True(t, strings.Contains(json, `"started":false,"open":false`), json)
	uassert.True(t, strings.Contains(Render("poll/3"), "It is for the members who join the group before it starts: 3 so far."), Render("poll/3"))
	uassert.True(t, strings.Contains(Render(""), "Pizza or tacos?](/r/"), Render(""))
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "the poll starts at "+stamp(polls[2].starts), func() { vote(cur, 3, 1, "gina_scheduled") })

	testing.SkipHeights(721)                         // 721 blocks of 5 s: the poll has started
	testing.SetRealm(testing.NewUserRealm(users[3])) // joins after the start: not in the poll
	Join(cross(cur), 3, commitments[3])
	json = PollJSON(3)
	uassert.True(t, strings.Contains(json, `"root":"`+scheduledRoot+`","members":3,"depth":2`), json)
	uassert.True(t, strings.Contains(json, `"started":true,"open":true`), json)

	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, "the proof is not valid for this poll and option", func() { vote(cur, 3, 0, "hal_after_start") })
	vote(cur, 3, 1, "gina_scheduled")
	uassert.Equal(t, scheduledRoot, hex.EncodeToString(polls[2].root)) // the first vote kept the snapshot
	uassert.True(t, strings.Contains(PollJSON(3), `"tally":[0,1]`), PollJSON(3))
	uassert.True(t, strings.Contains(Render("poll/3"), "For the 3 members who had joined when it started."), Render("poll/3"))

	// A poll that starts before anyone joins has nobody to vote.
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.Equal(t, uint64(4), CreateGroup(cross(cur), "Empty", true))
	uassert.Equal(t, uint64(4), CreatePoll(cross(cur), 4, "Anyone?", "a|b", 5, 60))
	testing.SkipHeights(61)
	uassert.AbortsWithMessage(t, cur, "nobody had joined the group when the poll started", func() { vote(cur, 4, 0, "gina_scheduled") })
}

func TestStartBoundary(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	gid := CreateGroup(cross(cur), "Boundary", true)
	id := CreatePoll(cross(cur), gid, "Edge?", "a|b", 60, 60)
	testing.SkipHeights(719) // 5 s before the start: still counts
	testing.SetRealm(testing.NewUserRealm(users[0]))
	Join(cross(cur), gid, commitments[0])
	testing.SkipHeights(1) // exactly the start: the poll has started, and this join is too late
	uassert.True(t, !time.Now().Before(polls[id-1].starts))
	testing.SetRealm(testing.NewUserRealm(users[1]))
	Join(cross(cur), gid, commitments[1])
	json := PollJSON(id)
	uassert.True(t, strings.Contains(json, `"members":1,"depth":1`), json)
	uassert.True(t, strings.Contains(json, `"started":true`), json)
}

func TestDepthFor(t *testing.T) {
	for n, d := range map[int]int{0: 1, 1: 1, 2: 1, 3: 2, 4: 2, 5: 3, 8: 3, 9: 4, 17: 5, 1 << 20: 20, 1<<20 + 1: 21} {
		uassert.Equal(t, d, depthFor(n))
	}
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
