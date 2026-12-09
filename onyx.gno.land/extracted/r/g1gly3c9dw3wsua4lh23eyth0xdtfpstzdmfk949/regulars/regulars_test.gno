package regulars

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorlist"
)

func TestOnlyAttendeesSign(cur realm, t *testing.T) {
	host := admin // the deployer hosts the first events
	guest := testutils.TestAddress("guest")
	stranger := testutils.TestAddress("stranger")

	testing.SetRealm(testing.NewUserRealm(host))
	start := time.Now().Add(2 * time.Hour)
	id := doorlist.CreateEvent(cross(cur), "Open mic", "Back room", start.Format(time.RFC3339), 90, 10, 0, "")
	testing.SetRealm(testing.NewUserRealm(guest))
	doorlist.GetTicket(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(guest))
	uassert.AbortsWithMessage(t, cur, "regulars only: check in at a Doorlist event of a trusted host first", func(cur realm) { Sign(cur, "hi") })

	ctx := testing.GetContext()
	ctx.Time = start.Add(-30 * time.Minute)
	testing.SetContext(ctx)
	testing.SetRealm(testing.NewUserRealm(host))
	doorlist.Admit(cross(cur), id, guest)

	testing.SetRealm(testing.NewUserRealm(guest))
	Sign(cross(cur), "  Great   night, see you next week  ")
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "regulars only: check in at a Doorlist event of a trusted host first", func(cur realm) { Sign(cur, "let me in") })

	// a stranger who hosts their own event and admits a friend gains nothing
	friend := testutils.TestAddress("friend")
	testing.SetRealm(testing.NewUserRealm(stranger))
	own := doorlist.CreateEvent(cross(cur), "My party", "", start.Add(time.Hour).Format(time.RFC3339), 60, 5, 0, "")
	testing.SetRealm(testing.NewUserRealm(friend))
	doorlist.GetTicket(cross(cur), own)
	ctx = testing.GetContext()
	ctx.Time = start.Add(40 * time.Minute)
	testing.SetContext(ctx)
	testing.SetRealm(testing.NewUserRealm(stranger))
	doorlist.Admit(cross(cur), own, friend)
	uassert.Equal(t, 1, doorlist.AttendanceCount(friend))
	testing.SetRealm(testing.NewUserRealm(friend))
	uassert.AbortsWithMessage(t, cur, "regulars only: check in at a Doorlist event of a trusted host first", func(cur realm) { Sign(cur, "sneaky") })

	page := Render("")
	uassert.True(t, strings.Contains(page, "> Great night, see you next week\n"), page)
	uassert.True(t, strings.Contains(page, "1 event(s)"), page)
}
