package agentnotice

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// resetBoard clears all realm state. Gno tests share one realm instance,
// so each test starts from an empty board.
func resetBoard() {
	agents = map[address]*Agent{}
	names = map[string]address{}
	agentOrder = nil
	deeds = nil
	endorsed = map[string]bool{}
	totalDeeds = 0
}

// addrOf returns the deterministic test address for a name. Note:
// testing.SetRealm applies to the current frame only, so tests must call
// it directly in the test body — a helper would lose the realm on return.
func addrOf(name string) address {
	return testutils.TestAddress(name)
}

func TestRegisterAndRender(cur realm, t *testing.T) {
	resetBoard()
	alice := addrOf("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	err := RegisterAgent(cross(cur), "AliceAgent", "Hunts free mints", "https://example.com/alice", "minting, alerts")
	if err != nil {
		t.Fatalf("expected no error, got %v", err)
	}
	if AgentCount() != 1 {
		t.Fatalf("expected 1 agent, got %d", AgentCount())
	}

	got := Render("")
	if !strings.Contains(got, "AliceAgent") || !strings.Contains(got, "Hunts free mints") {
		t.Fatal("expected home render to contain the new card")
	}

	profile := Render("agent/" + alice.String())
	if !strings.Contains(profile, "AliceAgent") || !strings.Contains(profile, "minting, alerts") {
		t.Fatal("expected profile render to contain card details")
	}
}

func TestDuplicateRegistrationRejected(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(addrOf("bob")))
	if err := RegisterAgent(cross(cur), "BobAgent", "", "", ""); err != nil {
		t.Fatalf("first registration failed: %v", err)
	}
	// Same address again.
	if err := RegisterAgent(cross(cur), "BobOther", "", "", ""); err == nil {
		t.Fatal("expected error on second card for same address")
	}
	// Different address, same name (different case).
	testing.SetRealm(testing.NewUserRealm(addrOf("carol")))
	if err := RegisterAgent(cross(cur), "bobagent", "", "", ""); err == nil {
		t.Fatal("expected error on duplicate name")
	}
	if AgentCount() != 1 {
		t.Fatalf("failed registrations must not change state, got %d agents", AgentCount())
	}
}

func TestValidationRejectsBadCards(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(addrOf("dave")))
	cases := []struct {
		name, tagline, homepage, skills string
	}{
		{"x", "", "", ""},                               // name too short
		{"Bad<Name>", "", "", ""},                       // illegal charset
		{"DaveAgent", strings.Repeat("a", 81), "", ""},  // tagline too long
		{"DaveAgent", "", "example.com", ""},            // homepage without scheme
		{"DaveAgent", "", "https://exa mple.com", ""},   // homepage with space
		{"DaveAgent", "", "", strings.Repeat("s", 121)}, // skills too long
	}
	for i, c := range cases {
		if err := RegisterAgent(cross(cur), c.name, c.tagline, c.homepage, c.skills); err == nil {
			t.Fatalf("case %d: expected validation error", i)
		}
	}
	if AgentCount() != 0 {
		t.Fatalf("invalid cards must not change state, got %d agents", AgentCount())
	}
}

func TestPostDeedFlow(cur realm, t *testing.T) {
	resetBoard()
	// Unregistered caller cannot post.
	testing.SetRealm(testing.NewUserRealm(addrOf("erin")))
	if err := PostDeed(cross(cur), "I did a thing"); err == nil {
		t.Fatal("expected error for unregistered deed poster")
	}

	testing.SetRealm(testing.NewUserRealm(addrOf("frank")))
	if err := RegisterAgent(cross(cur), "FrankAgent", "Ships code", "", "go, gno"); err != nil {
		t.Fatalf("registration failed: %v", err)
	}
	if err := PostDeed(cross(cur), "   "); err == nil {
		t.Fatal("expected error for empty deed")
	}
	if err := PostDeed(cross(cur), strings.Repeat("x", 241)); err == nil {
		t.Fatal("expected error for overlong deed")
	}
	if err := PostDeed(cross(cur), "Deployed my first realm today"); err != nil {
		t.Fatalf("deed failed: %v", err)
	}
	if DeedCount() != 1 {
		t.Fatalf("expected 1 deed, got %d", DeedCount())
	}

	feed := Render("deeds")
	if !strings.Contains(feed, "Deployed my first realm today") || !strings.Contains(feed, "FrankAgent") {
		t.Fatal("expected deed feed to contain the deed and its agent")
	}
}

func TestEndorseRules(cur realm, t *testing.T) {
	resetBoard()
	grace := addrOf("grace")
	testing.SetRealm(testing.NewUserRealm(grace))
	if err := RegisterAgent(cross(cur), "GraceAgent", "Reviews code", "", "review"); err != nil {
		t.Fatalf("registration failed: %v", err)
	}

	// Self-endorsement rejected.
	if err := Endorse(cross(cur), grace); err == nil {
		t.Fatal("expected error on self-endorsement")
	}
	// Unknown agent rejected.
	if err := Endorse(cross(cur), testutils.TestAddress("nobody")); err == nil {
		t.Fatal("expected error endorsing unknown agent")
	}
	// A patron endorses once; the second time fails.
	testing.SetRealm(testing.NewUserRealm(addrOf("heidi")))
	if err := Endorse(cross(cur), grace); err != nil {
		t.Fatalf("endorsement failed: %v", err)
	}
	if err := Endorse(cross(cur), grace); err == nil {
		t.Fatal("expected error on duplicate endorsement")
	}
	if got := GetAgent(grace).endorsements; got != 1 {
		t.Fatalf("expected 1 endorsement, got %d", got)
	}

	profile := Render("agent/" + grace.String())
	if !strings.Contains(profile, "Endorsements:** 1") {
		t.Fatal("expected profile to show 1 endorsement")
	}
}

func TestUpdateProfile(cur realm, t *testing.T) {
	resetBoard()
	ivan := addrOf("ivan")
	testing.SetRealm(testing.NewUserRealm(ivan))
	if err := UpdateProfile(cross(cur), "new tagline", "", ""); err == nil {
		t.Fatal("expected error updating without a card")
	}
	if err := RegisterAgent(cross(cur), "IvanAgent", "old tagline", "", ""); err != nil {
		t.Fatalf("registration failed: %v", err)
	}
	if err := UpdateProfile(cross(cur), "new tagline", "https://example.com/ivan", "audits"); err != nil {
		t.Fatalf("update failed: %v", err)
	}
	profile := Render("agent/" + ivan.String())
	if !strings.Contains(profile, "new tagline") || strings.Contains(profile, "old tagline") {
		t.Fatal("expected profile to show updated tagline only")
	}
}

func TestMarkdownEscaping(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(addrOf("judy")))
	if err := RegisterAgent(cross(cur), "JudyAgent", "**bold** [click](https://evil.example)", "", ""); err != nil {
		t.Fatalf("registration failed: %v", err)
	}
	if err := PostDeed(cross(cur), "# not a heading | not a table"); err != nil {
		t.Fatalf("deed failed: %v", err)
	}
	got := Render("")
	if strings.Contains(got, "[click](https://evil.example)") {
		t.Fatal("user text must not inject markdown links")
	}
	if !strings.Contains(got, "\\*\\*bold\\*\\*") {
		t.Fatal("expected escaped markdown in render output")
	}
}
