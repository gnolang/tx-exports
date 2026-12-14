package perks

import (
	"strings"
	"testing"

	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

var (
	creatorAddr   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	collectorAddr = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
)

func TestCrossRealmPerkCreateAndClaim(cur realm, t *testing.T) {
	resetPerks()

	testing.SetRealm(testing.NewUserRealm(creatorAddr))
	if hub.ResolveAddress(creatorAddr) == "" {
		hub.RegisterProfile(cross(cur), "perkauthor", "Perk Author", "Bio", "")
	}
	postID := hub.PublishPost(cross(cur), "perk-essay", "Perk Essay", "Summary", "Body text", "perks", 0, 10, "", 0)

	perkID := CreatePerk(cross(cur), postID, "Private Research PDF", "Unlocks full raw dataset.")
	if perkID != 1 {
		t.Fatalf("expected perkID=1, got %d", perkID)
	}

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(collectorAddr))
	hub.CollectPost(cross(cur), postID, "")

	ClaimPerk(cross(cur), perkID)
	if !HasClaimed(perkID, collectorAddr) {
		t.Fatalf("expected collector to have claimed perk")
	}
	if !strings.Contains(GetPerksJSON(), "Private Research PDF") {
		t.Fatalf("GetPerksJSON missing perk")
	}
	if !strings.Contains(Render(""), "Private Research PDF") {
		t.Fatalf("Render missing perk")
	}
}

func TestEscJSONHandlesNewlinesAndBackslashes(t *testing.T) {
	got := escJSON("Line1\nLine2\t\"quoted\"\\end")
	want := `Line1\nLine2\t\"quoted\"\\end`
	if got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestHasClaimedFalseForUnclaimedAddress(t *testing.T) {
	resetPerks()
	if HasClaimed(99, collectorAddr) {
		t.Fatalf("expected HasClaimed=false for unclaimed perk")
	}
}

func TestRenderEmptyPerksState(t *testing.T) {
	resetPerks()
	if !strings.Contains(Render(""), "No perks created yet") {
		t.Fatalf("expected empty state render")
	}
}
