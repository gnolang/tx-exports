package submitbox

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	receipts "gno.land/r/g1fdh27vu0aak039krvuged7dgqxhpvua6rhhdqt/receipts/v6"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

const (
	hashA = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
	hashB = "486ea46224d1bb4fb680f34f7c9ad96a8f24ec88be73ea8e5a6c65260e9cb8a7"
	hashC = "fcde2b2edba56bf408601fb721fe9b5c338d10ee429ea04fae5511b68fbf8fb9"
)

func open(cur realm, event string, seconds int64) {
	testing.SetRealm(testing.NewUserRealm(bob))
	receipts.Open(cross(cur), event, "Box test", "test event", time.Now().Unix()+seconds)
}

func record(cur realm, who address, event, hash string) int {
	testing.SetRealm(testing.NewUserRealm(who))
	return receipts.Record(cross(cur), event, "file", hash, "")
}

func submit(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	Submit(cross(cur), id)
}

func TestTakesOnTimeReceipt(cur realm, t *testing.T) {
	open(cur, "box-ontime", 3600)
	id := record(cur, alice, "box-ontime", hashA)
	submit(cur, alice, id)
	got, ok := Submitted("box-ontime", alice)
	urequire.True(t, ok)
	uassert.Equal(t, id, got)
	uassert.Equal(t, 1, Count("box-ontime"))
	page := Render("e/box-ontime")
	uassert.True(t, strings.Contains(page, "- **[#"), page)
	uassert.False(t, strings.Contains(page, "](:"), "links must be absolute: "+page)
}

func TestRefusesLateReceipt(cur realm, t *testing.T) {
	open(cur, "box-late", 10)
	testing.SkipHeights(3) // 15 seconds of block time: past the deadline
	id := record(cur, alice, "box-late", hashA)
	uassert.Equal(t, receipts.StatusAfterClose, receipts.Status(id))
	uassert.AbortsContains(t, cur, "was recorded after box-late closed", func() { submit(cur, alice, id) })
	uassert.Equal(t, 0, Count("box-late"))
}

func TestOnlyFilerCanSubmit(cur realm, t *testing.T) {
	open(cur, "box-owner", 3600)
	id := record(cur, alice, "box-owner", hashA)
	uassert.AbortsContains(t, cur, "can submit it", func() { submit(cur, bob, id) })
}

func TestRefusesEventWithoutDeadline(cur realm, t *testing.T) {
	id := record(cur, alice, "box-nodeadline", hashA)
	uassert.AbortsContains(t, cur, "has no deadline", func() { submit(cur, alice, id) })
}

func TestLatestSubmissionCounts(cur realm, t *testing.T) {
	open(cur, "box-again", 3600)
	first := record(cur, alice, "box-again", hashB)
	second := record(cur, alice, "box-again", hashC)
	submit(cur, alice, first)
	submit(cur, alice, second)
	got, _ := Submitted("box-again", alice)
	uassert.Equal(t, second, got)
	uassert.Equal(t, 1, Count("box-again"))
	uassert.AbortsContains(t, cur, "already your submission", func() { submit(cur, alice, second) })
	uassert.True(t, strings.Contains(Render("e/box-again"), "(replaces #"), Render("e/box-again"))
}

func TestHomeAndUnknown(cur realm, t *testing.T) {
	uassert.True(t, strings.Contains(Render(""), "Submission box"))
	uassert.True(t, strings.Contains(Render("e/nope"), "_No submissions for this event._"))
	uassert.AbortsContains(t, cur, "does not exist", func() { submit(cur, alice, 9999) })
}
