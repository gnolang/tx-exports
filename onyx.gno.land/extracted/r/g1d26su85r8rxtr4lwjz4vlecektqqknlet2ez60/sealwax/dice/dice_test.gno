package dice

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	host  = testutils.TestAddress("host")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const (
	saltA = "aaaaaaaaaaaaaaaa"
	saltB = "bbbbbbbbbbbbbbbb"
	saltC = "cccccccccccccccc"
)

func sealFor(id int, who address, words, salt string) string {
	return sealwax.Commitment(RoundID(id), who, words, salt)
}

func TestDiceTable(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := NewTable(cross(cur), "Friday night", "", 5, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), id, sealFor(id, alice, "fortune", saltA))
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), id, sealFor(id, bob, "the bold", saltB))
	_, ok := Result(id)
	uassert.False(t, ok)
	uassert.True(t, strings.Contains(Render(strconv.Itoa(id)), "Take a seat"))

	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "fortune", saltA)
	_, ok = Result(id)
	uassert.False(t, ok, "bob can still reveal")
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, "the bold", saltB)

	// Everybody opened: rolled immediately.
	out, ok := Result(id)
	urequire.True(t, ok)
	uassert.False(t, out.Void)
	urequire.Equal(t, 2, len(out.Rolls))
	for _, r := range out.Rolls {
		uassert.True(t, r.Die1 >= 1 && r.Die1 <= 6 && r.Die2 >= 1 && r.Die2 <= 6)
	}
	uassert.Equal(t, 2, len(out.Seating))
	uassert.True(t, out.Winner == alice || out.Winner == bob)

	// The seed is independently recomputable from public data.
	pre := "sealwax/v1/seed|" + RoundID(id) + "|" +
		string(alice) + "|7|fortune|16|" + saltA + "|" +
		string(bob) + "|8|the bold|16|" + saltB + "|"
	h := sha256.Sum256([]byte(pre))
	uassert.Equal(t, hex.EncodeToString(h[:]), out.SeedHex)

	page := Render(strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "The dice have spoken"), page)
	uassert.True(t, strings.Contains(page, out.SeedHex))
}

// Reviewer finding M2: a quitter must not be able to pick the outcome by
// choosing which of their seats to open. Any unopened seat voids the table.
func TestQuitterVoidsTable(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := NewTable(cross(cur), "Sybil night", "", 5, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), id, sealFor(id, alice, "a", saltA))
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), id, sealFor(id, bob, "b", saltB))
	testing.SetRealm(testing.NewUserRealm(carol))
	Join(cross(cur), id, sealFor(id, carol, "c", saltC))
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "a", saltA)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, "b", saltB)
	testing.SkipHeights(5)
	out, ok := Result(id)
	urequire.True(t, ok)
	uassert.True(t, out.Void)
	uassert.Equal(t, 0, len(out.Rolls))
	uassert.Equal(t, address(""), out.Winner)
	urequire.Equal(t, 1, len(out.Forfeited))
	uassert.Equal(t, carol, out.Forfeited[0])
	page := Render(strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "Table void"), page)
}

func TestPrivateTable(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := NewTable(cross(cur), "Invite only", string(alice)+" "+string(bob), 5, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), id, sealFor(id, alice, "a", saltA))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "this is a private table", func() { Join(cross(cur), id, sealFor(id, carol, "c", saltC)) })
	uassert.True(t, strings.Contains(Render(strconv.Itoa(id)), "2 invited"))
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsContains(t, cur, "invalid player address", func() { NewTable(cross(cur), "x", "nope", 5, 5) })
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() { NewTable(cross(cur), "x", "", 5, 5) })
	testing.SetOriginSend(nil)
}

func TestNobodyReveals(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := NewTable(cross(cur), "Ghost table", "", 2, 2)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), id, sealFor(id, alice, "x", saltA))
	testing.SkipHeights(4)
	out, ok := Result(id)
	uassert.True(t, ok)
	uassert.True(t, out.Void)
}

func TestTieBreakIsDeterministic(cur realm, t *testing.T) {
	// Many single-player tables never tie; a table with many players is
	// likely to. Just check the outcome is stable and consistent.
	testing.SetRealm(testing.NewUserRealm(host))
	id := NewTable(cross(cur), "Crowd", "", 3, 30)
	players := []address{}
	for i := 0; i < 12; i++ {
		p := testutils.TestAddress("p" + strconv.Itoa(i))
		players = append(players, p)
		testing.SetRealm(testing.NewUserRealm(p))
		Join(cross(cur), id, sealFor(id, p, "w"+strconv.Itoa(i), "salt-salt-salt-"+strconv.Itoa(i)))
	}
	testing.SkipHeights(3)
	for i, p := range players {
		testing.SetRealm(testing.NewUserRealm(p))
		Reveal(cross(cur), id, "w"+strconv.Itoa(i), "salt-salt-salt-"+strconv.Itoa(i))
	}
	// Closed early: everybody revealed.
	out1, ok := Result(id)
	urequire.True(t, ok)
	out2, _ := Result(id)
	uassert.Equal(t, out1.Winner, out2.Winner)
	best := 0
	for _, r := range out1.Rolls {
		if r.Total() > best {
			best = r.Total()
		}
	}
	winnerTotal := 0
	ties := 0
	for _, r := range out1.Rolls {
		if r.Player == out1.Winner {
			winnerTotal = r.Total()
		}
		if r.Total() == best {
			ties++
		}
	}
	uassert.Equal(t, best, winnerTotal)
	uassert.Equal(t, ties > 1, out1.TieBreak)
}

func TestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsContains(t, cur, "name", func() { NewTable(cross(cur), "", "", 5, 5) })
	uassert.AbortsContains(t, cur, "phase lengths", func() { NewTable(cross(cur), "x", "", 5, 0) })
	uassert.AbortsWithMessage(t, cur, "table not found", func() { Join(cross(cur), 999, sealFor(1, alice, "x", saltA)) })
	id := NewTable(cross(cur), "Long words", "", 2, 2)
	testing.SetRealm(testing.NewUserRealm(alice))
	long := strings.Repeat("w", MaxWordsLen+1)
	Join(cross(cur), id, sealFor(id, alice, long, saltA))
	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, sealwax.ErrValueTooLong.Error(), func() { Reveal(cross(cur), id, long, saltA) })
	page := Render(strconv.Itoa(id) + "/seal?addr=" + string(alice) + "&words=" + long + "&salt=" + saltA)
	uassert.True(t, strings.Contains(page, "at most"))
}
