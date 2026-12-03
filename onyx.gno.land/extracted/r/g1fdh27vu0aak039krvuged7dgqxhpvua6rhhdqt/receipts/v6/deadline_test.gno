package receipts

import (
	"chain/runtime"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

// blockSeconds is how far testing.SkipHeights(1) moves block time.
const blockSeconds = 5

func openIn(cur realm, event string, seconds int64) {
	testing.SetRealm(testing.NewUserRealm(bob))
	Open(cross(cur), event, "Demo hackathon", "Opened by a participant, not the organizer", time.Now().Unix()+seconds)
}

func TestDeadlineBoundary(cur realm, t *testing.T) {
	reset()
	openIn(cur, "hack", 2*blockSeconds)

	testing.SetRealm(testing.NewUserRealm(alice))
	early := Record(cross(cur), "hack", "early", helloHash, "")
	uassert.Equal(t, StatusBeforeClose, Status(early))

	// Exactly at the deadline still counts as before close.
	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm(bob))
	atClose := Record(cross(cur), "hack", "at close", helloHash, "")
	uassert.Equal(t, StatusBeforeClose, Status(atClose))

	// One block (5 seconds) later is after close.
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(alice))
	lateID := Record(cross(cur), "hack", "late", otherHash, "")
	uassert.Equal(t, StatusAfterClose, Status(lateID))

	_, _, opener, _, _, before, after, ok := EventInfo("hack")
	uassert.True(t, ok)
	uassert.Equal(t, bob.String(), opener.String())
	uassert.Equal(t, 2, before)
	uassert.Equal(t, 1, after)

	r := Render("r/" + itoa(lateID))
	uassert.True(t, strings.Contains(r, "⏰ After close, 1m late"), r)
	uassert.True(t, strings.Contains(r, "Not checked against the organizer"), r)
	uassert.True(t, strings.Contains(Render("r/"+itoa(early)), "✅ Before close"))
	uassert.True(t, strings.Contains(Render("v/"+itoa(early)+"/"+helloHash), "✅ Before close"))

	ev := Render("e/hack")
	uassert.True(t, strings.Contains(ev, "**Opened by `"+bob.String()+"`"), ev)
	uassert.True(t, strings.Contains(ev, "check that the organizer published this address"), ev)
	uassert.True(t, strings.Contains(ev, "✅ 2 before close · ⏰ 1 after"), ev)
	uassert.True(t, strings.Contains(Render(""), "[hack](" + to("e/hack") + ") · 3 receipt(s) · has a deadline"), Render(""))
}

func TestOpenRules(cur realm, t *testing.T) {
	reset()
	openIn(cur, "hack", 60)

	// Nobody can open the same event again, the opener included.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "event already opened by "+bob.String()+" at block "+strconv.FormatInt(runtime.ChainHeight(), 10), func() {
		Open(cross(cur), "hack", "again", "", time.Now().Unix()+3600)
	})

	// An event that already has receipts cannot be opened afterwards.
	testing.SetRealm(testing.NewUserRealm(alice))
	Record(cross(cur), "used", "file", helloHash, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "event already has receipts: an event can only be opened before its first receipt", func() {
		Open(cross(cur), "used", "late open", "", time.Now().Unix()+3600)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "deadline must be in the future", func() {
		Open(cross(cur), "past", "t", "", time.Now().Unix())
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "deadline must be within 5 years", func() {
		Open(cross(cur), "far", "t", "", time.Now().Unix()+6*365*24*3600)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "event may only use a-z, 0-9 and '-'", func() {
		Open(cross(cur), "Bad", "t", "", time.Now().Unix()+60)
	})
}

func TestUnopenedEventHasNoDeadline(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Record(cross(cur), "plain", "file", helloHash, "")
	uassert.Equal(t, StatusNoDeadline, Status(id))
	uassert.Equal(t, "", Status(99))
	_, _, _, _, _, _, _, ok := EventInfo("plain")
	uassert.False(t, ok)
	r := Render("r/" + itoa(id))
	uassert.False(t, strings.Contains(r, "Deadline"), r)
	uassert.False(t, strings.Contains(Render(""), "has a deadline"))
}

func TestLateFormat(t *testing.T) {
	uassert.Equal(t, "1m", late(1))
	uassert.Equal(t, "1m", late(60))
	uassert.Equal(t, "3h 12m", late(3*3600+11*60+30))
	uassert.Equal(t, "2d 4h", late(2*86400+4*3600+59))
}

func itoa(n int) string { return padTrim(padID(n)) }

func padTrim(s string) string { return strings.TrimLeft(s, "0") }

func TestWorstCaseDeadlinePagesStaySmall(cur realm, t *testing.T) {
	reset()
	long := strings.Repeat("|", maxTitleLen)
	longNote := strings.Repeat("|", maxNoteLen)
	names := []string{}
	for i := 0; i < 12; i++ {
		name := strings.Repeat("e", maxEventLen-2) + padID(i)[8:]
		names = append(names, name)
		testing.SetRealm(testing.NewUserRealm(bob))
		Open(cross(cur), name, long, longNote, time.Now().Unix()+3600)
	}
	for i := 0; i < 20; i++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		h := padID(i)
		Record(cross(cur), names[i%12], long, strings.Repeat("f", 54)+h, longNote)
	}
	paths := []string{"", "e/" + names[0], "a/" + alice.String(), "r/1", "v/1/" + strings.Repeat("f", 54) + padID(0)}
	for _, path := range paths {
		out := Render(path)
		uassert.True(t, len(out) < 4000, path+" is "+padID(len(out))+" bytes")
	}
}

// The same file recorded under two events must read as two different lines:
// on a phone the old table cut titles and wrapped the block number, so #4 and
// #5 of one bundle looked alike.
func TestSameFileTwoEventsReadApart(cur realm, t *testing.T) {
	reset()
	openIn(cur, "hack", 3600)
	openIn(cur, "late", blockSeconds)
	testing.SetRealm(testing.NewUserRealm(alice))
	onTime := Record(cross(cur), "hack", "bundle.tar", helloHash, "")
	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm(alice))
	lateID := Record(cross(cur), "late", "bundle.tar", helloHash, "")

	home := Render("")
	uassert.False(t, strings.Contains(home, "|---"), "no table on the home page: "+home)
	uassert.True(t, strings.Contains(home, "[#"+itoa(onTime)+"]("+to("r/"+itoa(onTime))+")** ✅ before close · block"), home)
	uassert.True(t, strings.Contains(home, "[#"+itoa(lateID)+"]("+to("r/"+itoa(lateID))+")** ⏰ after close · block"), home)
	uassert.True(t, strings.Contains(home, "· hack ·") && strings.Contains(home, "· late ·"), "each line names its event: "+home)
	uassert.True(t, strings.Contains(home, "`"+helloHash[:hashShown]+"`"), home)

	// The receipt page repeats the opener's own words next to the verdict they set.
	uassert.True(t, strings.Contains(Render("r/"+itoa(onTime)), "Opener's note (self-declared):** Opened by a participant"), Render("r/"+itoa(onTime)))
}
