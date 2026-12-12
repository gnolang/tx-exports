package storage

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// In unit tests cur.Previous() is this realm itself, which is not the
// writer, so the exported write API must refuse; the internals are tested
// directly. The logic realm's tests exercise the authorized path.

func TestStorage(cur realm, t *testing.T) {
	alice, bob := testutils.TestAddress("alice"), testutils.TestAddress("bob")

	t.Run("only the writer may write", func(cur realm, t *testing.T) {
		msg := "unauthorized: only gno.land/r/nym-thoughtcrime001/tc/v1 may write"
		uassert.AbortsWithMessage(t, cur, msg, func() { AddThread(cross(cur), alice, "t", "b", nil) })
		uassert.AbortsWithMessage(t, cur, msg, func() { SetNick(cross(cur), alice, "x") })
		if ThreadCount() != 0 {
			t.Fatal("unauthorized write stored")
		}
	})

	t.Run("threads and indexes", func(cur realm, t *testing.T) {
		addThread(alice, "one", "b1", []string{"go", "gno"})
		addThread(bob, "two", "b2", []string{"gno"})
		addThread(alice, "three", "b3", nil)
		if ThreadCount() != 3 || GetThread(2).Title != "two" || GetThread(4) != nil {
			t.Fatal("threads")
		}
		if n := Newest(0, 2); len(n) != 2 || n[0].ID != 3 || n[1].ID != 2 {
			t.Fatal("newest")
		}
		if n := Newest(2, 10); len(n) != 1 || n[0].ID != 1 {
			t.Fatal("newest offset")
		}
		if TagSize("gno") != 2 || TagSize("go") != 1 || TagSize("x") != 0 || ByTag("gno", 0, 10)[0].ID != 2 {
			t.Fatal("tag index")
		}
		if AuthorSize(alice.String()) != 2 || ByAuthor(alice.String(), 0, 10)[0].ID != 3 {
			t.Fatal("author index")
		}
		tags, counts := TopTags(5)
		if len(tags) != 2 || tags[0] != "gno" || counts[0] != 2 || tags[1] != "go" || counts[1] != 1 {
			t.Fatal("top tags")
		}
	})

	t.Run("replies", func(cur realm, t *testing.T) {
		if addReply(1, bob, 0, "r1") != 1 || addReply(1, alice, 1, "r2") != 2 {
			t.Fatal("reply ids")
		}
		uassert.PanicsWithMessage(t, cur, "no such reply", func() { addReply(1, bob, 9, "x") })
		uassert.PanicsWithMessage(t, cur, "no such thread", func() { addReply(9, bob, 0, "x") })
		th := GetThread(1)
		if th.ReplyCount() != 2 || th.Reply(2).QuoteOf != 1 || len(th.Replies(1, 10)) != 1 {
			t.Fatal("replies")
		}
	})

	t.Run("votes and top", func(cur realm, t *testing.T) {
		setVote(1, 0, bob, 1)
		setVote(2, 0, alice, -1)
		if GetThread(1).Score != 1 || VoteOf(1, 0, bob) != 1 {
			t.Fatal("vote")
		}
		if tp := Top(0, 3); tp[0].ID != 1 || tp[1].ID != 3 || tp[2].ID != 2 {
			t.Fatal("top order")
		}
		setVote(1, 0, bob, -1)
		setVote(1, 0, bob, 0)
		if GetThread(1).Score != 0 || VoteOf(1, 0, bob) != 0 || Top(0, 1)[0].ID != 3 {
			t.Fatal("vote change")
		}
		setVote(1, 1, alice, 1)
		if GetThread(1).Reply(1).Score != 1 {
			t.Fatal("reply vote")
		}
		uassert.PanicsWithMessage(t, cur, "invalid vote", func() { setVote(1, 0, bob, 2) })
	})

	t.Run("tips", func(cur realm, t *testing.T) {
		addTip(1, 0, 99)
		addTip(1, 2, 5)
		if GetThread(1).Tips != 99 || GetThread(1).Reply(2).Tips != 5 {
			t.Fatal("tips")
		}
	})

	t.Run("profiles", func(cur realm, t *testing.T) {
		setNick(alice, "Alice")
		uassert.PanicsWithMessage(t, cur, "nickname already taken", func() { setNick(bob, "alice") })
		setNick(alice, "Alice2")
		setNick(bob, "alice") // freed
		setNick(bob, "")
		setNick(bob, "Alice") // freed again
		if n, _ := GetProfile(alice.String()); n != "Alice2" {
			t.Fatal("nick")
		}
	})
}
