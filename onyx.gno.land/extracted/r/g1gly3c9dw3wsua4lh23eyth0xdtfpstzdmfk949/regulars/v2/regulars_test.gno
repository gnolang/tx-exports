package regulars

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorcode/v2"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	doorlist "gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorlist/v2"
)

const refused = "regulars only: check in with a door code at an event of a trusted host first"

func TestOnlyDoorCheckInsOfTrustedHostsCount(cur realm, t *testing.T) {
	host := admin // the deployer hosts the first events
	guest := testutils.TestAddress("guest")
	handGuest := testutils.TestAddress("hand-guest")
	stranger := testutils.TestAddress("stranger")
	friend := testutils.TestAddress("friend")
	seed := []byte("wall-test-seed16")

	testing.SetRealm(testing.NewUserRealm(host))
	start := time.Now().Add(2 * time.Hour)
	id := doorlist.CreateEvent(cross(cur), "Open mic", "Back room", start.Format(time.RFC3339), 90, 10, 0, 1, 0, 0, "")
	for _, g := range []address{guest, handGuest} {
		testing.SetRealm(testing.NewUserRealm(g))
		doorlist.GetTicket(cross(cur), id)
	}

	opens := start.Add(-20 * time.Minute)
	testing.SetRealm(testing.NewUserRealm(host))
	doorlist.OpenDoor(cross(cur), id, doorcode.Anchor(seed, 60), opens.Unix(), 60, 60)
	ctx := testing.GetContext()
	ctx.Time = opens.Add(65 * time.Second)
	testing.SetContext(ctx)

	testing.SetRealm(testing.NewUserRealm(guest))
	uassert.AbortsWithMessage(t, cur, refused, func(cur realm) { Sign(cur, "hi") })
	doorlist.CheckIn(cross(cur), id, doorcode.CodeAt(seed, 60, 1))
	testing.SetRealm(testing.NewUserRealm(host))
	doorlist.Admit(cross(cur), id, handGuest)

	testing.SetRealm(testing.NewUserRealm(guest))
	Sign(cross(cur), "  Great   night, see you next week  ")
	// a host's word is not enough for this wall
	testing.SetRealm(testing.NewUserRealm(handGuest))
	uassert.AbortsWithMessage(t, cur, refused, func(cur realm) { Sign(cur, "me too") })

	// a stranger who runs their own door for a friend gains nothing either
	testing.SetRealm(testing.NewUserRealm(stranger))
	own := doorlist.CreateEvent(cross(cur), "My party", "", start.Add(time.Hour).Format(time.RFC3339), 60, 5, 0, 1, 0, 0, "")
	testing.SetRealm(testing.NewUserRealm(friend))
	doorlist.GetTicket(cross(cur), own)
	testing.SetRealm(testing.NewUserRealm(stranger))
	doorlist.OpenDoor(cross(cur), own, doorcode.Anchor(seed, 60), opens.Unix(), 60, 60)
	testing.SetRealm(testing.NewUserRealm(friend))
	doorlist.CheckIn(cross(cur), own, doorcode.CodeAt(seed, 60, 1))
	uassert.True(t, doorlist.DoorVerified(own, friend))
	uassert.AbortsWithMessage(t, cur, refused, func(cur realm) { Sign(cur, "sneaky") })

	page := Render("")
	uassert.True(t, strings.Contains(page, "> Great night, see you next week\n"), page)
	uassert.True(t, strings.Contains(page, "1 event(s)"), page)
	uassert.Equal(t, 1, Visits(guest))
	uassert.Equal(t, 0, Visits(handGuest))
}
