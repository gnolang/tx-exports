package circle

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	crier "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/v3"
)

var (
	self     = "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/circle/v3"
	selfAddr = chain.PackageAddress(self)
	ana      = testutils.TestAddress("ana")
	budi     = testutils.TestAddress("budi")
	citra    = testutils.TestAddress("citra")
	stranger = testutils.TestAddress("stranger")
	three    = ana.String() + ", " + budi.String() + ", " + citra.String()
)

const unit = int64(1000000)

func reset() {
	circles = nil
	held = 0
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// pay calls Contribute as `who` with `amount` ugnot attached. The test
// context does not move OriginSend coins, so the transfer is mirrored by hand.
func pay(cur realm, who address, id uint64, amount int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	coins := chain.Coins{{"ugnot", amount}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(selfAddr, coins)
	Contribute(cross(cur), id)
	testing.SetOriginSend(nil)
}

func newest(to address) *crier.Notice {
	for id := uint64(2000); id > 0; id-- {
		if n := crier.Get(to, id); n != nil {
			return n
		}
	}
	return nil
}

// has reports whether `to` holds a notice of this kind and title from this realm.
func has(to address, kind, title string) bool {
	for id := uint64(1); id <= 2000; id++ {
		n := crier.Get(to, id)
		if n != nil && n.From == self && string(n.Kind) == kind && n.Title == title {
			return true
		}
	}
	return false
}

func itoa(i int) string { return strconv.Itoa(i) }

// Creating a circle opens round 1, and every member gets an action notice
// from this realm linking to the prefilled Contribute form.
func TestCreateNotifiesEveryMember(cur realm, t *testing.T) {
	reset()
	before := crier.Unread(citra)
	testing.SetRealm(testing.NewUserRealm(ana))
	id := Create(cross(cur), "Tavern circle", unit, three)
	uassert.Equal(t, uint64(1), id)

	uassert.Equal(t, before+1, crier.Unread(citra))
	for _, m := range []address{ana, budi, citra} {
		n := newest(m)
		uassert.Equal(t, self, n.From)
		uassert.Equal(t, "action", string(n.Kind))
		uassert.Equal(t, "Round 1 of Tavern circle is due: 1 GNOT", n.Title)
		uassert.Equal(t, "/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/circle/v3$help&func=Contribute&id=1&.send=1000000ugnot", n.Link)
	}
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "include yourself", func() { Create(cross(cur), "x", unit, three) })
	testing.SetRealm(testing.NewUserRealm(ana))
	uassert.AbortsContains(t, cur, "2 to 12", func() { Create(cross(cur), "x", unit, ana.String()) })
	uassert.AbortsContains(t, cur, "listed twice", func() { Create(cross(cur), "x", unit, ana.String()+","+ana.String()) })
	uassert.AbortsContains(t, cur, "invalid member", func() { Create(cross(cur), "x", unit, ana.String()+",g1nope") })
	uassert.AbortsContains(t, cur, "between 1000 ugnot", func() { Create(cross(cur), "x", 999, three) })
	uassert.AbortsContains(t, cur, "name too long", func() { Create(cross(cur), strings.Repeat("n", 41), unit, three) })
	uassert.AbortsContains(t, cur, "empty title", func() { Create(cross(cur), " ", unit, three) })

	var many []string
	for i := 0; i < 13; i++ {
		many = append(many, testutils.TestAddress("m"+strings.Repeat("x", i)).String())
	}
	many[0] = ana.String()
	uassert.AbortsContains(t, cur, "2 to 12", func() { Create(cross(cur), "x", unit, strings.Join(many, ",")) })
}

func TestWrongAmountAndCaller(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ana))
	id := Create(cross(cur), "Strict", unit, three)

	testing.SetOriginSend(chain.Coins{{"ugnot", unit - 1}})
	uassert.AbortsContains(t, cur, "send exactly 1000000ugnot", func() { Contribute(cross(cur), id) })
	testing.SetOriginSend(chain.Coins{{"ugnot", unit + 1}})
	uassert.AbortsContains(t, cur, "send exactly", func() { Contribute(cross(cur), id) })
	testing.SetOriginSend(chain.Coins{{"ugnot", unit}, {"foo", 1}})
	uassert.AbortsContains(t, cur, "send exactly", func() { Contribute(cross(cur), id) })
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "send exactly", func() { Contribute(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(chain.Coins{{"ugnot", unit}})
	uassert.AbortsContains(t, cur, "not in this circle", func() { Contribute(cross(cur), id) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/middleman"))
	uassert.AbortsContains(t, cur, "directly from your wallet", func() { Contribute(cross(cur), id) })
	testing.SetOriginSend(nil)

	pay(cur, ana, id, unit)
	testing.SetRealm(testing.NewUserRealm(ana))
	testing.SetOriginSend(chain.Coins{{"ugnot", unit}})
	uassert.AbortsContains(t, cur, "already paid", func() { Contribute(cross(cur), id) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, unit, Held())
}

// A full circle: 3 rounds, each pot goes to the next member, everyone ends
// where they started, and the realm holds exactly the unpaid contributions
// at every step.
func TestFullCircleConservesThePot(cur realm, t *testing.T) {
	reset()
	start := balance(selfAddr)
	testing.SetRealm(testing.NewUserRealm(ana))
	id := Create(cross(cur), "Full", unit, three)
	members := []address{ana, budi, citra}
	got := map[address]int64{}

	for round := 1; round <= 3; round++ {
		recipient := members[round-1]
		before := balance(recipient)
		for k, m := range members {
			pay(cur, m, id, unit)
			if k < 2 {
				uassert.Equal(t, int64(k+1)*unit, Held())
				uassert.Equal(t, start+Held(), balance(selfAddr))
			}
		}
		got[recipient] = balance(recipient) - before
		uassert.Equal(t, int64(0), Held())
		uassert.Equal(t, start, balance(selfAddr))

		uassert.True(t, has(recipient, "payment", "You received the Full pot: 3 GNOT"))
		for _, m := range members {
			if round < 3 {
				n := newest(m)
				uassert.Equal(t, "Round "+itoa(round+1)+" of Full is due: 1 GNOT", n.Title)
				uassert.Equal(t, "Round "+itoa(round)+" paid 3 GNOT to "+nameOf(recipient)+
					". This round's pot goes to "+nameOf(members[round])+".", n.Body)
			}
		}
	}
	for _, m := range members {
		uassert.Equal(t, 3*unit, got[m])
	}
	c := Get(id)
	uassert.Equal(t, 4, c.Round)
	uassert.Equal(t, 9*unit, c.PaidOut)
	testing.SetRealm(testing.NewUserRealm(ana))
	testing.SetOriginSend(chain.Coins{{"ugnot", unit}})
	uassert.AbortsContains(t, cur, "finished", func() { Contribute(cross(cur), id) })
	testing.SetOriginSend(nil)
}

// Withdraw returns an unfinished round's contribution, and only that.
func TestWithdraw(cur realm, t *testing.T) {
	reset()
	start := balance(selfAddr)
	testing.SetRealm(testing.NewUserRealm(ana))
	id := Create(cross(cur), "Leaky", unit, three)
	pay(cur, budi, id, unit)

	before := balance(budi)
	testing.SetRealm(testing.NewUserRealm(budi))
	Withdraw(cross(cur), id)
	uassert.Equal(t, before+unit, balance(budi))
	uassert.Equal(t, int64(0), Held())
	uassert.Equal(t, start, balance(selfAddr))
	uassert.AbortsContains(t, cur, "nothing to withdraw", func() { Withdraw(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "nothing to withdraw", func() { Withdraw(cross(cur), id) })
}

func TestRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ana))
	id := Create(cross(cur), "Tavern [circle]", unit, three)
	pay(cur, ana, id, unit)

	home := Render("")
	uassert.True(t, strings.Contains(home, `Tavern \[circle\]`), home)
	uassert.True(t, strings.Contains(home, "round 1 of 3, 1/3 paid"), home)

	page := Render("c/1")
	uassert.True(t, strings.Contains(page, "## Round 1: 1 of 3 paid"), page)
	uassert.True(t, strings.Contains(page, "`#..`"), page)
	uassert.True(t, strings.Contains(page, "Contribute&.send=1000000ugnot&id=1"), page)
	uassert.True(t, strings.Contains(page, "| 2 | "), page)
	uassert.Equal(t, "# Not found\n", Render("c/7"))
}

// A member who mutes this realm in Crier stops getting notices, but the
// circle keeps working: Notify returns 0 instead of failing the payout.
func TestMutedMemberDoesNotStallPayout(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(budi))
	crier.Mute(cross(cur), self)
	before := crier.Unread(budi)

	testing.SetRealm(testing.NewUserRealm(ana))
	id := Create(cross(cur), "Quiet", unit, ana.String()+","+budi.String())
	pay(cur, ana, id, unit)
	pay(cur, budi, id, unit)
	uassert.Equal(t, 2, Get(id).Round)
	uassert.Equal(t, before, crier.Unread(budi))

	testing.SetRealm(testing.NewUserRealm(budi))
	crier.Unmute(cross(cur), self)
}

// Crier keeps at most 20 unread notices per sender in an inbox. A full
// 12-member circle, where nobody dismisses anything, must still deliver every
// round's reminder and the last pot's payment notice: each member gets one
// notice per round plus one when their pot pays, 13 in all, under the cap.
func TestTwelveMembersStayUnderCrierCap(cur realm, t *testing.T) {
	reset()
	var members []address
	var list []string
	for i := 0; i < MaxMembers; i++ {
		m := testutils.TestAddress("twelve" + itoa(i))
		members = append(members, m)
		list = append(list, m.String())
	}
	testing.SetRealm(testing.NewUserRealm(members[0]))
	id := Create(cross(cur), "Dozen", 1000, strings.Join(list, ","))
	for round := 1; round <= MaxMembers; round++ {
		for _, m := range members {
			pay(cur, m, id, 1000)
		}
	}
	uassert.Equal(t, MaxMembers+1, Get(id).Round)
	for _, m := range members {
		uassert.Equal(t, MaxMembers+1, crier.Unread(m), m.String())
	}
	last := members[MaxMembers-1]
	uassert.True(t, has(last, "payment", "You received the Dozen pot: 0.012 GNOT"))
}

// Bech32 also parses in upper case, so "G1..." and "g1..." are the same
// account as two different strings. Members are stored in lower case: no
// duplicate slips past the check, and the member can pay their own slot.
func TestMemberAddressesAreCanonical(cur realm, t *testing.T) {
	reset()
	upper := strings.ToUpper(budi.String())
	testing.SetRealm(testing.NewUserRealm(ana))
	uassert.AbortsContains(t, cur, "listed twice", func() {
		Create(cross(cur), "x", unit, ana.String()+","+budi.String()+","+upper)
	})
	id := Create(cross(cur), "Caps", unit, ana.String()+","+upper)
	uassert.Equal(t, budi, Get(id).Members[1])
	pay(cur, ana, id, unit)
	pay(cur, budi, id, unit)
	uassert.Equal(t, 2, Get(id).Round)
}

