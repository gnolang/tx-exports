package crier

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/p/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/notice"
)

var (
	alice = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	bob   = address("g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn")

	questRealm = "gno.land/r/demo/questboard"
	otherRealm = "gno.land/r/demo/arisan"
)

func reset() {
	nextID = 0
	inboxes = avl.Tree{}
	senders = avl.Tree{}
	totalSent = 0
	totalGone = 0
	live = 0
}

// The sender recorded is the calling realm's path, taken from the VM frame.
// A realm cannot claim to be another realm.
func TestNotifyRecordsCallingRealm(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	id := Notify(cross(cur), alice, "action", "Your quest #4 was claimed", "", "/r/demo/questboard:q/4")
	uassert.Equal(t, uint64(1), id)

	n := Get(alice, id)
	uassert.Equal(t, questRealm, n.From)
	uassert.True(t, n.FromCode)
	uassert.Equal(t, alice, n.To)
	uassert.Equal(t, 1, Unread(alice))
}

// A wallet can notify too; the sender is its address and FromCode is false.
func TestNotifyFromWallet(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	id := Notify(cross(cur), alice, "info", "gm", "", "")
	n := Get(alice, id)
	uassert.Equal(t, bob.String(), n.From)
	uassert.False(t, n.FromCode)
}

func TestNotifyRejectsBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	uassert.AbortsContains(t, cur, "unknown kind", func() {
		Notify(cross(cur), alice, "spam", "x", "", "")
	})
	uassert.AbortsContains(t, cur, "link must start", func() {
		Notify(cross(cur), alice, "info", "x", "", "https://evil.example")
	})
	uassert.AbortsContains(t, cur, "invalid recipient", func() {
		Notify(cross(cur), address("nope"), "info", "x", "", "")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "cannot notify yourself", func() {
		Notify(cross(cur), alice, "info", "x", "", "")
	})
}

// Muting drops notices without failing the sender's transaction.
func TestMuteDropsWithoutPanicking(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Mute(cross(cur), questRealm)
	uassert.True(t, IsMuted(alice, questRealm))

	testing.SetRealm(testing.NewCodeRealm(questRealm))
	id := Notify(cross(cur), alice, "info", "hello", "", "")
	uassert.Equal(t, uint64(0), id)
	uassert.Equal(t, 0, Unread(alice))

	// other senders still get through
	testing.SetRealm(testing.NewCodeRealm(otherRealm))
	uassert.Equal(t, uint64(1), Notify(cross(cur), alice, "info", "round due", "", ""))

	testing.SetRealm(testing.NewUserRealm(alice))
	Unmute(cross(cur), questRealm)
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	uassert.Equal(t, uint64(2), Notify(cross(cur), alice, "info", "hello again", "", ""))
}

// One sender cannot keep more than MaxUnreadPerSender unread notices in one
// inbox; dismissing frees room again.
func TestPerSenderCap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	for i := 0; i < MaxUnreadPerSender; i++ {
		if Notify(cross(cur), alice, "info", "n", "", "") == 0 {
			t.Fatalf("notice %d dropped too early", i)
		}
	}
	uassert.Equal(t, uint64(0), Notify(cross(cur), alice, "info", "one too many", "", ""))
	uassert.Equal(t, MaxUnreadPerSender, Unread(alice))

	testing.SetRealm(testing.NewUserRealm(alice))
	Dismiss(cross(cur), 1)

	testing.SetRealm(testing.NewCodeRealm(questRealm))
	uassert.NotEqual(t, uint64(0), Notify(cross(cur), alice, "info", "fits again", "", ""))
}

// Only the recipient can dismiss, and only from a direct wallet call.
func TestDismissOwnership(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	id := Notify(cross(cur), alice, "info", "x", "", "")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "empty inbox", func() {
		Dismiss(cross(cur), id)
	})

	testing.SetRealm(testing.NewCodeRealm(otherRealm))
	uassert.AbortsContains(t, cur, "directly from your wallet", func() {
		Dismiss(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Dismiss(cross(cur), id)
	uassert.Equal(t, 0, Unread(alice))
	uassert.True(t, Get(alice, id) == nil)
	uassert.AbortsContains(t, cur, "no such notice", func() {
		Dismiss(cross(cur), id)
	})
}

// Every notice ever created is either live or dismissed, never both, never lost.
func TestConservation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	for i := 0; i < 7; i++ {
		Notify(cross(cur), alice, "info", "a", "", "")
	}
	testing.SetRealm(testing.NewCodeRealm(otherRealm))
	for i := 0; i < 5; i++ {
		Notify(cross(cur), bob, "payment", "b", "", "")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Dismiss(cross(cur), 3)
	uassert.Equal(t, 6, DismissAll(cross(cur)))

	sum := Unread(alice) + Unread(bob)
	uassert.Equal(t, sum, live)
	uassert.Equal(t, totalSent, live+totalGone)
	uassert.Equal(t, 12, totalSent)
	uassert.Equal(t, 5, live)
	uassert.Equal(t, 0, Unread(alice))
	uassert.Equal(t, 5, Unread(bob))
}

func TestBindChannel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "64 lowercase hex", func() {
		BindChannel(cross(cur), "telegram:12345")
	})
	h := strings.Repeat("ab", 32)
	BindChannel(cross(cur), h)
	uassert.Equal(t, h, inboxOf(alice, false).channel)
	UnbindChannel(cross(cur))
	uassert.Equal(t, "", inboxOf(alice, false).channel)
}

func TestRenderInbox(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/gnoland/boards2/v0"))
	Notify(cross(cur), alice, "info", "New reply to [your](https://x) thread", "", "/r/gnoland/boards2/v0:test/1")
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	Notify(cross(cur), alice, "action", "Quest claimed", "Approve it", "")

	out := Render("inbox/" + alice.String())
	uassert.True(t, strings.Contains(out, "(official realm)"), "boards2 is official")
	uassert.True(t, strings.Contains(out, "(community realm)"), "questboard is community")
	uassert.True(t, strings.Contains(out, `\[your\]\(https://x\)`), "title is escaped")
	uassert.True(t, strings.Contains(out, `<gno-form exec="Dismiss">`), "dismiss form")
	uassert.True(t, strings.Contains(out, "[!WARNING] Action needed"), "action alert")
	uassert.True(t, strings.Index(out, "Quest claimed") < strings.Index(out, "New reply"), "newest first")

	home := Render("")
	uassert.True(t, strings.Contains(home, "### 2"), "stats")
	uassert.True(t, strings.Contains(Render("n/"+alice.String()+"/1"), "Notice #1"))
	uassert.True(t, strings.Contains(Render("n/"+alice.String()+"/99"), "Dismissed or never sent"))
	uassert.True(t, strings.Contains(Render("inbox/nobody-here"), "Unknown address"))
}

// Dismissing from the middle keeps the order of the rest.
func TestDismissMiddle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(questRealm))
	for i := 0; i < 3; i++ {
		Notify(cross(cur), alice, "info", "n", "", "")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Dismiss(cross(cur), 2)
	ib := inboxOf(alice, false)
	uassert.Equal(t, 2, len(ib.items))
	uassert.Equal(t, uint64(1), idOf(ib.items[0]))
	uassert.Equal(t, uint64(3), idOf(ib.items[1]))
}

// The inbox as a whole is capped, across all senders.
func TestInboxCap(cur realm, t *testing.T) {
	reset()
	for s := 0; s*MaxUnreadPerSender < MaxInbox; s++ {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/s" + strings.Repeat("x", s+1)))
		for i := 0; i < MaxUnreadPerSender; i++ {
			Notify(cross(cur), alice, "info", "n", "", "")
		}
	}
	uassert.Equal(t, MaxInbox, Unread(alice))
	testing.SetRealm(testing.NewCodeRealm(otherRealm))
	uassert.Equal(t, uint64(0), Notify(cross(cur), alice, "info", "no room", "", ""))
}

// Every field survives encode/decode, including text full of separators
// that markdown or a naive split would choke on.
func TestEncodingRoundTrip(t *testing.T) {
	title := "a|b:c/d [x](y) 100%"
	body := "line one\nline two | still body"
	s := encode(42, 1669804, notice.Payment, "gno.land/r/demo/arisan", title, body, "/r/demo/arisan:c/1")
	n := decode(alice, s)
	uassert.Equal(t, uint64(42), n.ID)
	uassert.Equal(t, int64(1669804), n.Height)
	uassert.Equal(t, "payment", string(n.Kind))
	uassert.Equal(t, "gno.land/r/demo/arisan", n.From)
	uassert.True(t, n.FromCode)
	uassert.Equal(t, title, n.Title)
	uassert.Equal(t, body, n.Body)
	uassert.Equal(t, "/r/demo/arisan:c/1", n.Link)
	uassert.False(t, decode(alice, encode(1, 1, notice.Info, bob.String(), "t", "", "")).FromCode)
}

func TestJSON(cur realm, t *testing.T) {
	reset()
	uassert.Equal(t, `{"address":"`+alice.String()+`","unread":0,"received":0,"cleared":0,"channel":"","muted":[],"notices":[]}`, InboxJSON(alice))

	testing.SetRealm(testing.NewCodeRealm(questRealm))
	Notify(cross(cur), alice, "action", `Say "hi" <b>`, "a\\b\nc", "/r/demo/questboard:q/4")
	testing.SetRealm(testing.NewUserRealm(alice))
	Mute(cross(cur), otherRealm)

	got := InboxJSON(alice)
	uassert.True(t, strings.Contains(got, `"title":"Say \"hi\" \`+`u003cb\`+`u003e"`), "title "+got)
	uassert.True(t, strings.Contains(got, `"body":"a\\b\nc"`), "body "+got)
	uassert.True(t, strings.Contains(got, `"muted":["gno.land/r/demo/arisan"]`), "muted "+got)
	uassert.True(t, strings.Contains(got, `"fromCode":true`), "fc "+got)

	s := StatsJSON()
	uassert.True(t, strings.Contains(s, `"sent":1,"live":1,"dismissed":0,"inboxes":1`), s)
	uassert.True(t, strings.Contains(s, `{"from":"gno.land/r/demo/questboard","fromCode":true,"sent":1,"dismissed":0,"dropped":0}`), s)
}

// Mute and Unmute normalize the sender the same way, so " path " undoes "path".
func TestUnmuteTrims(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Mute(cross(cur), " "+questRealm+" ")
	uassert.True(t, IsMuted(alice, questRealm))
	Unmute(cross(cur), " "+questRealm+" ")
	uassert.False(t, IsMuted(alice, questRealm))
}
