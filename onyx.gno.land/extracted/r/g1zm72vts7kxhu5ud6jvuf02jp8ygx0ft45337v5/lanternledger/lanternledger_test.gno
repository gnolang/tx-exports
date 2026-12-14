package lanternledger

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestPostPledgeConfirm(cur realm, t *testing.T) {
	poster := testutils.TestAddress("poster")
	helper := testutils.TestAddress("helper")
	testing.SetRealm(testing.NewUserRealm(poster))
	id := PostTask(cross(cur), "Water the tavern plants", "Three pots by the door")
	uassert.Equal(t, uint64(1), id)
	testing.SetRealm(testing.NewUserRealm(helper))
	Pledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(poster))
	ConfirmDone(cross(cur), id)
	out := Render("")
	uassert.True(t, strings.Contains(out, "Water the tavern plants"))
	uassert.True(t, strings.Contains(out, "done"))
}
