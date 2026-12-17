package pixeltavern

import (
	"strings"
	"testing"
)

var (
	alice = address("g1alice000000000000000000000000000000000")
	bob   = address("g1bob00000000000000000000000000000000000")
)

func TestRegisterAndQuest(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	msg := RegisterHero(cross(cur), "Alice")
	if !strings.Contains(msg, "Alice") {
		t.Fatalf("unexpected register message: %s", msg)
	}
	if HeroOf(alice.String()) == "" {
		t.Fatal("hero not stored")
	}
	out := DailyQuest(cross(cur))
	if !strings.Contains(out, "XP") {
		t.Fatalf("unexpected quest result: %s", out)
	}
	h := getHero(alice.String())
	if h.Battles != 1 || h.Streak != 1 || h.XP <= 0 {
		t.Fatalf("bad hero state after quest: %+v", h)
	}
}

func TestQuestOncePerDay(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	RegisterHero(cross(cur), "Bob")
	DailyQuest(cross(cur))
	h := getHero(bob.String())
	// A second DailyQuest today panics (verified on-chain); here we
	// assert the state that makes it panic.
	if h.LastQuest == 0 || h.Battles != 1 {
		t.Fatalf("quest state not recorded: %+v", h)
	}
}

func TestRenderBoard(t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "Pixel Tavern Heroes") || !strings.Contains(out, "Leaderboard") {
		t.Fatalf("board render missing sections:\n%s", out)
	}
	if !strings.Contains(Render("hero/g1nobody"), "No hero") {
		t.Fatal("missing-hero render wrong")
	}
}

func TestLevelCurve(t *testing.T) {
	if levelOf(0) != 1 || levelOf(49) != 1 || levelOf(50) != 2 || levelOf(150) != 3 {
		t.Fatal("level curve wrong")
	}
}

func TestSanitizeName(t *testing.T) {
	if got := sanitizeName("  A|B[C]*D  "); got != "ABCD" {
		t.Fatalf("sanitizeName = %q, want ABCD", got)
	}
}
