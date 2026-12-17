package redknock

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// TestSubmitRunAsUser makes the real crossing call as a user account. It is
// Gno-only: scripts/realm-go.sh leaves this file out because Go has no
// cross(). Interrealm spec v2, section 5.
func TestSubmitRunAsUser(cur realm, t *testing.T) {
	reset()
	dana := testutils.TestAddress("dana")
	testing.SetRealm(testing.NewUserRealm(dana))
	day := Today()
	tape, score := play(day, false)
	if r := SubmitRun(cross(cur), day, tape, score); r != 1 {
		t.Fatalf("rank %d", r)
	}
	if !strings.Contains(LeaderboardJSON(day), dana.String()) {
		t.Errorf("the caller's address was not stored: %s", LeaderboardJSON(day))
	}
}
