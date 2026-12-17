package poll

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

func TestPollV2_R15_SyncFromHostUpdatesOptionsAtZeroVotes(cur realm, t *testing.T) {
	owner := testutils.TestAddress("v2-r15-owner")
	voter := testutils.TestAddress("v2-r15-voter")

	testing.SetRealm(testing.NewCodeRealm(croftHostPkgPath))
	SyncFromHost(cross(cur), owner, "r15poll", "Best chain? :: Gno ; Cosmos")

	// Same question, updated options while TotalVotes == 0 -> must update!
	SyncFromHost(cross(cur), owner, "r15poll", "Best chain? :: Gno ; Tendermint ; IBC")
	p := getPoll(owner, "r15poll")
	if p == nil || len(p.Options) != 3 || p.Options[2] != "IBC" {
		t.Fatalf("R-15: expected options to update at 0 votes, got %+v", p)
	}

	// Cast 1 vote -> subsequent SyncFromHost must NOT overwrite options.
	testing.SetRealm(testing.NewUserRealm(voter))
	Vote(cross(cur), owner, "r15poll", 0)

	testing.SetRealm(testing.NewCodeRealm(croftHostPkgPath))
	SyncFromHost(cross(cur), owner, "r15poll", "Best chain? :: X ; Y")
	p = getPoll(owner, "r15poll")
	if len(p.Options) != 3 || p.Options[0] != "Gno" {
		t.Fatalf("R-15: poll options must not change after votes exist, got %+v", p.Options)
	}

	// Oversized cfg must be rejected by parsePollCfg.
	huge := "Q :: " + strings.Repeat("a", croftkit.MaxSlotCfgBytes) + " ; B"
	if _, _, err := parsePollCfg(huge); err == nil {
		t.Fatalf("R-15: expected oversized poll cfg to fail")
	}
}
