package questboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	crier "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/v3"
)

var (
	self     = "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/questboard/v3"
	selfAddr = chain.PackageAddress(self)
	poster   = testutils.TestAddress("poster")
	hunter   = testutils.TestAddress("hunter")
	other    = testutils.TestAddress("other")
)

func reset() {
	quests = nil
	escrow = 0
	paidOut = 0
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// post calls Post as `who` with `reward` ugnot attached. The test context
// does not move OriginSend coins, so the transfer is mirrored by hand.
func post(cur realm, who address, title string, reward int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(who))
	coins := chain.Coins{{"ugnot", reward}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(selfAddr, coins)
	id := Post(cross(cur), title)
	testing.SetOriginSend(nil)
	return id
}

// newest returns the newest notice in `to`'s Crier inbox, or nil.
func newest(to address) *crier.Notice {
	for id := uint64(2000); id > 0; id-- {
		if n := crier.Get(to, id); n != nil {
			return n
		}
	}
	return nil
}

func TestHappyPath(cur realm, t *testing.T) {
	reset()
	id := post(cur, poster, "Translate the README to Spanish", 2000000)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(2000000), Escrow())

	posterUnread := crier.Unread(poster)
	testing.SetRealm(testing.NewUserRealm(hunter))
	Claim(cross(cur), id)
	uassert.Equal(t, string(Claimed), string(Get(id).Status))

	// The poster gets exactly one notice, and Crier records this realm as
	// the sender, not the hunter's wallet.
	uassert.Equal(t, posterUnread+1, crier.Unread(poster))
	n := newest(poster)
	uassert.Equal(t, self, n.From)
	uassert.True(t, n.FromCode)
	uassert.Equal(t, "action", string(n.Kind))
	uassert.True(t, strings.Contains(n.Title, `claimed "Translate the README to Spanish". Approve to pay 2 GNOT`), n.Title)
	uassert.Equal(t, "/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/questboard/v3$help&func=Approve&id=1&hunter="+hunter.String(), n.Link)

	before := balance(hunter)
	testing.SetRealm(testing.NewUserRealm(poster))
	Approve(cross(cur), id, hunter)
	uassert.Equal(t, before+2000000, balance(hunter))
	uassert.Equal(t, string(Paid), string(Get(id).Status))
	uassert.Equal(t, int64(0), Escrow())

	p := newest(hunter)
	uassert.Equal(t, "payment", string(p.Kind))
	uassert.Equal(t, self, p.From)
	uassert.Equal(t, `You were paid 2 GNOT for "Translate the README to Spanish"`, p.Title)
}

func TestWrongCaller(cur realm, t *testing.T) {
	reset()
	id := post(cur, poster, "Fix a typo", 1000000)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsContains(t, cur, "your own quest", func() { Claim(cross(cur), id) })
	uassert.AbortsContains(t, cur, "not claimed", func() { Approve(cross(cur), id, hunter) })

	testing.SetRealm(testing.NewUserRealm(hunter))
	uassert.AbortsContains(t, cur, "only the poster", func() { Cancel(cross(cur), id) })
	Claim(cross(cur), id)
	uassert.AbortsContains(t, cur, "only the poster", func() { Approve(cross(cur), id, hunter) })
	uassert.AbortsContains(t, cur, "only the poster", func() { Reject(cross(cur), id, hunter) })

	// A realm in between is refused, so OriginSend can't be spent twice.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/middleman"))
	uassert.AbortsContains(t, cur, "directly from your wallet", func() { Approve(cross(cur), id, hunter) })
	uassert.AbortsContains(t, cur, "directly from your wallet", func() { Post(cross(cur), "x") })

	testing.SetRealm(testing.NewUserRealm(hunter))
	uassert.AbortsContains(t, cur, "no such quest", func() { Claim(cross(cur), 99) })
}

func TestDoubleClaim(cur realm, t *testing.T) {
	reset()
	id := post(cur, poster, "Review my realm", 1000000)
	testing.SetRealm(testing.NewUserRealm(hunter))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsContains(t, cur, "not open", func() { Claim(cross(cur), id) })
	uassert.Equal(t, hunter, Get(id).Hunter)

	// Rejecting reopens it, tells the first hunter, and lets someone else claim.
	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id, hunter)
	n := newest(hunter)
	uassert.Equal(t, "info", string(n.Kind))
	uassert.True(t, strings.Contains(n.Title, `rejected your claim on "Review my realm"`), n.Title)
	testing.SetRealm(testing.NewUserRealm(other))
	Claim(cross(cur), id)
	uassert.Equal(t, other, Get(id).Hunter)

	testing.SetRealm(testing.NewUserRealm(poster))
	Approve(cross(cur), id, other)
	uassert.AbortsContains(t, cur, "not claimed", func() { Approve(cross(cur), id, other) })
	uassert.AbortsContains(t, cur, "only an open quest", func() { Cancel(cross(cur), id) })
}

func TestPostValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsContains(t, cur, "send the reward", func() { Post(cross(cur), "No reward") })
	testing.SetOriginSend(chain.Coins{{"ugnot", 999}})
	uassert.AbortsContains(t, cur, "at least 1000ugnot", func() { Post(cross(cur), "Too small") })
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	uassert.AbortsContains(t, cur, "title too long", func() { Post(cross(cur), strings.Repeat("x", 61)) })
	uassert.AbortsContains(t, cur, "empty title", func() { Post(cross(cur), "   ") })
	uassert.AbortsContains(t, cur, "control characters", func() { Post(cross(cur), "a\x00b") })
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}, {"foo", 1}})
	uassert.AbortsContains(t, cur, "send the reward", func() { Post(cross(cur), "Two coins") })
	testing.SetOriginSend(nil)
}

// The realm's balance moves exactly with the escrow: every ugnot that came
// in with Post is either still held for an open or claimed quest, or went
// out to a hunter or back to a poster.
func TestEscrowConservation(cur realm, t *testing.T) {
	reset()
	start := balance(selfAddr)
	a := post(cur, poster, "A", 3000000)
	b := post(cur, poster, "B", 1500000)
	c := post(cur, other, "C", 700000)
	d := post(cur, other, "D", 250000)
	uassert.Equal(t, start+5450000, balance(selfAddr))

	testing.SetRealm(testing.NewUserRealm(hunter))
	Claim(cross(cur), a)
	Claim(cross(cur), c)
	testing.SetRealm(testing.NewUserRealm(poster))
	Approve(cross(cur), a, hunter) // 3 GNOT out
	Cancel(cross(cur), b)  // 1.5 GNOT back
	testing.SetRealm(testing.NewUserRealm(other))
	Reject(cross(cur), c, hunter)
	Cancel(cross(cur), d) // 0.25 GNOT back

	held := int64(0)
	for _, q := range quests {
		if q.Status == Open || q.Status == Claimed {
			held += q.Reward
		}
	}
	uassert.Equal(t, int64(700000), held)
	uassert.Equal(t, held, Escrow())
	uassert.Equal(t, start+held, balance(selfAddr))
	uassert.Equal(t, int64(3000000), paidOut)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	id := post(cur, poster, "Write [docs](https://x)", 2500000)
	testing.SetRealm(testing.NewUserRealm(hunter))
	Claim(cross(cur), id)

	home := Render("")
	uassert.True(t, strings.Contains(home, "### 2.5 GNOT"), "escrow stat")
	uassert.True(t, strings.Contains(home, `Write \[docs\]\(https://x\)`), "title is escaped")
	uassert.True(t, strings.Contains(home, "Post&.send=1000000ugnot"), "post button sends coins: "+home)

	page := Render("q/1")
	uassert.True(t, strings.Contains(page, "func=Approve&hunter="+hunter.String()+"&id=1"), page)
	uassert.True(t, strings.Contains(page, "### claimed"), page)
	uassert.Equal(t, "# Not found\n", Render("q/9"))
	uassert.Equal(t, "# Not found\n", Render("nope"))
}

func TestFormat(t *testing.T) {
	uassert.Equal(t, "2 GNOT", gnot(2000000))
	uassert.Equal(t, "1.5 GNOT", gnot(1500000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
	long := clip(strings.Repeat("é", 100))
	uassert.True(t, len(long) <= 140)
	uassert.True(t, strings.HasSuffix(long, "é..."), long)
}

// A Claim notice stays in the poster's inbox until they dismiss it. If the
// first hunter is rejected and someone else claims, the old notice must not
// become a button that pays the new hunter: each link names its hunter, and
// Approve refuses when the quest is now claimed by someone else.
func TestStaleApproveLinkCannotPayNewHunter(cur realm, t *testing.T) {
	reset()
	id := post(cur, poster, "Audit the escrow", 1000000)
	testing.SetRealm(testing.NewUserRealm(hunter))
	Claim(cross(cur), id)
	first := newest(poster).Link

	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id, hunter)
	testing.SetRealm(testing.NewUserRealm(other))
	Claim(cross(cur), id)
	second := newest(poster).Link

	uassert.NotEqual(t, first, second)
	uassert.True(t, strings.HasSuffix(first, "&hunter="+hunter.String()), first)

	// Submitting the old notice's form is refused; nothing moves.
	before := balance(other)
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsContains(t, cur, "not "+hunter.String(), func() { Approve(cross(cur), id, hunter) })
	uassert.AbortsContains(t, cur, "not "+hunter.String(), func() { Reject(cross(cur), id, hunter) })
	uassert.Equal(t, before, balance(other))
	uassert.Equal(t, int64(1000000), Escrow())

	Approve(cross(cur), id, other)
	uassert.Equal(t, before+1000000, balance(other))
}
