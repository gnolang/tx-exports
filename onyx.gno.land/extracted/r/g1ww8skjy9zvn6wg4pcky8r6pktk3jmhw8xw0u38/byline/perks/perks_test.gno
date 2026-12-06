package perks

import (
	"strings"
	"testing"

	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/hub"
)

var (
	creatorAddr   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	collectorAddr = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	strangerAddr  = address("g1m7z09peykm6tlj8y6947ehzdyjsxf92gjan93m")
)

func TestCrossRealmCollectorGate(cur realm, t *testing.T) {
	resetPerks()

	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	hub.RegisterProfile(cross(cur), "clara_perks", "Clara", "Creator", "")
	postID := hub.PublishPost(cross(cur), "vip-essay", "VIP Essay", "Summary", "Body text", "vip", 0, 10, "", 0)

	perkID := CreatePerk(cross(cur), postID, "Private Reader Salon", "Access for edition holders.")
	if perkID != 1 {
		t.Fatalf("expected perkID 1, got %d", perkID)
	}

	// Collector collects edition on hub, then claims perk cross-realm
	testing.SetRealm(testing.NewUserRealm(collectorAddr))
	hub.CollectPost(cross(cur), postID, "")
	ClaimPerk(cross(cur), perkID)

	if !HasClaimed(perkID, collectorAddr) {
		t.Fatal("expected collector to have claimed perk")
	}
	if HasClaimed(perkID, strangerAddr) {
		t.Fatal("stranger should not have claimed perk")
	}

	out := Render("")
	if !strings.Contains(out, "Private Reader Salon") || !strings.Contains(out, "Claims: 1") {
		t.Fatalf("unexpected Render output: %s", out)
	}
}


