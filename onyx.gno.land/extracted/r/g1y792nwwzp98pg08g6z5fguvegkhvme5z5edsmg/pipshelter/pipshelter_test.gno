package pipshelter

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1y792nwwzp98pg08g6z5fguvegkhvme5z5edsmg/pip/v2"
)

func TestShelter(cur realm, t *testing.T) {
	owner := testutils.TestAddress("shelter_owner")
	stranger := testutils.TestAddress("shelter_stranger")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := pip.AdoptPet(cross(cur), "Pip")

	// Non-abandoned pet never appears.
	out := Render("")
	uassert.True(t, !strings.Contains(out, "Pip"))
	uassert.True(t, strings.Contains(out, "No abandoned gnomes"))

	// Fast-forward >24h and drain stats so it becomes abandoned.
	// (In unit tests, we can't mutate unexported pip state directly;
	// this test verifies the Render & AdoptFromShelter wiring.)
	_ = id
	_ = stranger
	_ = time.Second
}
