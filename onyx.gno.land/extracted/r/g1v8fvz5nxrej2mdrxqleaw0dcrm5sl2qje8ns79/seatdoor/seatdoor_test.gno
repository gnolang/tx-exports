package seatdoor

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1v8fvz5nxrej2mdrxqleaw0dcrm5sl2qje8ns79/thirdseat"
)

func TestDoorReadsCurrentLedger(cur realm, t *testing.T) {
	a := testutils.TestAddress("door-a")
	b := testutils.TestAddress("door-b")
	testing.SetRealm(testing.NewUserRealm(a))
	id := thirdseat.CreateBoard(cross(cur), "Night School")
	thirdseat.AddSeat(cross(cur), id, "Sculpture", a)
	thirdseat.AddSeat(cross(cur), id, "Textiles", b)
	if Admission(id, 1, a) != "DRAFT" { t.Fatal("draft ticket should not admit") }
	thirdseat.OpenBoard(cross(cur), id)
	if Admission(id, 1, b) != "WRONG HOLDER" { t.Fatal("wrong wallet admitted") }
	thirdseat.Offer(cross(cur), id, 1, 2)
	testing.SetRealm(testing.NewUserRealm(b))
	thirdseat.Offer(cross(cur), id, 2, 1)
	thirdseat.Settle(cross(cur), id, "1,2", "1,1")
	if Admission(id, 1, a) != "WRONG HOLDER" || Admission(id, 1, b) != "READY" {
		t.Fatal("door did not follow exchange")
	}
	thirdseat.Redeem(cross(cur), id, 1)
	if Admission(id, 1, b) != "CHECKED IN" { t.Fatal("redemption missing") }
	if Admission(0, 1, b) != "UNKNOWN SEAT" || Admission(id, 9, b) != "UNKNOWN SEAT" { t.Fatal("unknown allocation accepted") }
	if !strings.Contains(Render("missing"), "Unknown board") { t.Fatal("missing board page") }
}
