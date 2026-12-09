package forumtest

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/ufmt/v0"
)

// In unit tests cur.Previous() is the realm itself, so we exercise the
// internal functions (which take the caller identity explicitly); the thin
// exported wrappers are verified on a live chain.

func user(name string, send int64) address {
	a := testutils.TestAddress(name)
	if send > 0 {
		testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", send)})
	} else {
		testing.SetOriginSend(nil)
	}
	return a
}

func TestAll(cur realm, t *testing.T) {
	testing.IssueCoins(cur.Address(), chain.Coins{chain.NewCoin("ugnot", 100_000_000)})
	alice, bob := user("alice", 0), user("bob", 0)

	t.Run("profiles", func(cur realm, t *testing.T) {
		setNickname(alice, "Alice")
		setBio(alice, "hi")
		uassert.PanicsWithMessage(t, cur, "nickname already taken", func() { setNickname(bob, "alice") })
		uassert.PanicsWithMessage(t, cur, "nickname may contain only letters, digits, _ and -", func() { setNickname(bob, "a b") })
		setNickname(alice, "Alice2")
		setNickname(bob, "alice") // freed
		setNickname(bob, "")
		if DisplayName(alice) != "Alice2" || !strings.Contains(DisplayName(bob), "…") {
			t.Fatal("display names")
		}
	})

	t.Run("thread", func(cur realm, t *testing.T) {
		user("alice", feeThread())
		if id := createThread(cross(cur), alice, true, "general", "Hello [world]", "First *post*", "Go, gno,go"); id != 1 {
			t.Fatal("id")
		}
		if len(threads[0].Tags) != 2 {
			t.Fatal("tag dedupe")
		}
	})

	t.Run("free-form categories", func(cur realm, t *testing.T) {
		if !validCategory("rust-lang") || !validCategory("a1") || validCategory("") || validCategory("Up") || validCategory("a b") || validCategory(strings.Repeat("x", 25)) {
			t.Fatal("category format")
		}
	})

	t.Run("thread validation", func(cur realm, t *testing.T) {
		bad := ufmt.Sprintf("send exactly %d%s", feeThread(), Denom)
		user("alice", feeThread()-1)
		uassert.AbortsWithMessage(t, cur, bad, func() { createThread(cross(cur), alice, true, "general", "x", "y", "") })
		user("alice", 0)
		uassert.AbortsWithMessage(t, cur, bad, func() { createThread(cross(cur), alice, true, "general", "x", "y", "") })
		user("alice", feeThread())
		uassert.AbortsWithMessage(t, cur, "paid operations must be called directly by a user", func() { createThread(cross(cur), alice, false, "general", "x", "y", "") })
		uassert.AbortsWithMessage(t, cur, "invalid category (a-z, 0-9, -, up to 24 bytes)", func() { createThread(cross(cur), alice, true, "No pe!", "x", "y", "") })
		uassert.AbortsWithMessage(t, cur, "tags may contain only a-z, 0-9, - and _", func() { createThread(cross(cur), alice, true, "general", "x", "y", "bad tag!") })
		uassert.AbortsWithMessage(t, cur, ufmt.Sprintf("body exceeds %d bytes", MaxBodyBytes), func() {
			createThread(cross(cur), alice, true, "general", "x", strings.Repeat("a", MaxBodyBytes+1), "")
		})
		if len(threads) != 1 {
			t.Fatal("invalid threads were stored")
		}
	})

	t.Run("reply", func(cur realm, t *testing.T) {
		user("bob", feeReply())
		if reply(cross(cur), bob, true, 1, 0, "reply one") != 1 {
			t.Fatal("rid")
		}
	})
	t.Run("reply quoting", func(cur realm, t *testing.T) {
		user("alice", feeReply())
		reply(cross(cur), alice, true, 1, 1, "quoting\nbob")
		uassert.AbortsWithMessage(t, cur, "no such reply", func() { reply(cross(cur), alice, true, 1, 9, "x") })
		uassert.AbortsWithMessage(t, cur, "no such thread", func() { reply(cross(cur), alice, true, 7, 0, "x") })
	})

	t.Run("votes", func(cur realm, t *testing.T) {
		vote(bob, 1, 0, true)
		vote(bob, 1, 0, true) // withdraw
		vote(bob, 1, 0, false)
		if threads[0].Score != -1 {
			t.Fatalf("score %d", threads[0].Score)
		}
		vote(bob, 1, 0, true) // flip
		if threads[0].Score != 1 {
			t.Fatalf("score %d", threads[0].Score)
		}
		uassert.PanicsWithMessage(t, cur, "cannot vote on your own post", func() { vote(alice, 1, 0, true) })
		vote(alice, 1, 1, true)
		if threads[0].Replies[0].Score != 1 {
			t.Fatal("reply score")
		}
	})

	t.Run("tips", func(cur realm, t *testing.T) {
		user("bob", 10_000)
		tip(cross(cur), bob, true, 1, 0)
		if threads[0].Tips != 9_900 {
			t.Fatalf("tips %d", threads[0].Tips)
		}
		user("alice", 10_000)
		uassert.AbortsWithMessage(t, cur, "cannot tip yourself", func() { tip(cross(cur), alice, true, 1, 0) })
		user("bob", 99)
		uassert.AbortsWithMessage(t, cur, "send at least 100ugnot", func() { tip(cross(cur), bob, true, 1, 0) })
	})

	t.Run("render", func(cur realm, t *testing.T) {
		for _, p := range []string{"", "?sort=top&page=3", "c/general", "tag/go", "t/1", "t/1?sort=top&page=2", "u/" + alice.String(), "search?q=hello", "t/99", "bogus"} {
			if Render(p) == "" {
				t.Fatal("empty render " + p)
			}
		}
		out := Render("t/1")
		if !strings.Contains(out, "Hello \\[world\\]") || !strings.Contains(out, "reply one") || !strings.Contains(out, "(re #1)") {
			t.Fatal(out)
		}
		if !strings.Contains(Render("tag/go"), "Hello") || !strings.Contains(Render("search?q=first"), "Hello") {
			t.Fatal("index/search")
		}
	})

	t.Run("json and dump", func(cur realm, t *testing.T) {
		nasty := "Quote \" back\\slash \\n tab\t | [x](y) <b> *s* _u_ `c` ząb 日本 😀\n\n### Replies (9)\n\n**#7** fake\n\n> q\n\n```\ncode\n```\nhttps://x.org/a.mp4"
		user("alice", feeThread())
		id := createThread(cross(cur), alice, true, "culture", "Tytuł \"cytat\" [a] *b* ą 😀", nasty, "video, a_b")
		user("bob", feeReply())
		r1 := reply(cross(cur), bob, true, id, 0, nasty)
		user("alice", feeReply())
		reply(cross(cur), alice, true, id, r1, "re: "+nasty)
		vote(bob, id, 0, true)

		js := ThreadsJSON("", "", "new", 1)
		if !strings.Contains(js, `"total":2`) || !strings.Contains(js, `\u0105`) || !strings.Contains(js, `\ud83d\ude00`) {
			t.Fatal(js)
		}
		for _, c := range js {
			if c > 126 {
				t.Fatal("non-ascii in json")
			}
		}
		if !strings.Contains(ThreadsJSON("", "video", "top", 1), `"total":1`) || !strings.Contains(ThreadsJSON("culture", "", "new", 9), `"page":1`) {
			t.Fatal("filters")
		}
		tj := ThreadJSON(id, "new", 1)
		if !strings.Contains(tj, `"quote":1`) || !strings.Contains(tj, `"quoteText":"`) || !strings.Contains(tj, `"replyList":[`) {
			t.Fatal(tj)
		}
		if ThreadJSON(99, "", 1) != `{"error":"not found"}` || !strings.Contains(UserJSON(alice.String()), `"threads":[{`) || !strings.Contains(SearchJSON("TYTU"), `"total":1`) {
			t.Fatal("misc")
		}
		println("@@DUMP list", ThreadsJSON("", "", "new", 1))
		println("@@DUMP thread", tj)
		println("@@RENDER list", jstr(Render("")))
		println("@@RENDER thread", jstr(Render("t/"+jint(id))))
		println("@@RENDER user", jstr(Render("u/"+alice.String())))
		println("@@RENDER search", jstr(Render("search?q=tytu")))
	})
}
