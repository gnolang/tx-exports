package thirdseat

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestBulkRosterRequiresOrganizerAndEmptyDraft(cur realm, t *testing.T) {
	host := testutils.TestAddress("bulk-host")
	other := testutils.TestAddress("bulk-participant")
	testing.SetRealm(testing.NewUserRealm(host))
	id := CreateBoard(cross(cur), "Workshop")
	AssertEmptyDraft(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "organizer required", func() { AssertEmptyDraft(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(host))
	AddSeat(cross(cur), id, "Ink", other)
	uassert.AbortsWithMessage(t, cur, "bulk roster requires an empty draft", func() { AssertEmptyDraft(cross(cur), id) })
	AddSeat(cross(cur), id, "Metal", host)
	OpenBoard(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "bulk roster requires an empty draft", func() { AssertEmptyDraft(cross(cur), id) })
}
