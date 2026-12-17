package hearthstead

import (
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestRuinsAreOpenAndNeverAbandoned(cur realm, t *testing.T) {
	reset()
	seedRuins()
	if len(sites) != numRuins {
		t.Fatalf("want %d ruins, got %d", numRuins, len(sites))
	}
	for i, r := range ruinSpecs {
		if !buildableTerrain(terrainAt(r.X, r.Y)) {
			t.Fatalf("ruin %d stands on %s", i+1, terrainNames[terrainAt(r.X, r.Y)])
		}
		if sites[i].Ruin != i+1 || siteAt[key(r.X, r.Y)] != sites[i].ID {
			t.Fatalf("ruin %d not indexed", i+1)
		}
	}
	sweep(time.Now().Add(30 * 24 * time.Hour))
	if len(sites) != numRuins {
		t.Fatal("ruins must never be abandoned")
	}
}

func TestRestoringARuinBringsAPageHome(cur realm, t *testing.T) {
	reset()
	seedRuins()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	s := ruinSiteOf(4) // Grandma Ilse's House: 30 wood, 20 stone
	give(alice, Bundle{Wood: 100, Stone: 100})
	ContributeBundle(cross(cur), s.ID, 30, 20, 0, 0)
	if unlocked[4] == nil || pagesBack() != 1 {
		t.Fatal("restoring Ilse's house should bring page 5 home")
	}
	if len(unlocked[4].By) != 1 || unlocked[4].By[0] != alice {
		t.Fatal("Alice should be written next to the page")
	}
	b := buildings[len(buildings)-1]
	if b.Ruin != 5 || b.Kind != House {
		t.Fatal("the restored house should remember it was a ruin")
	}
	out := Render("ledger")
	if !strings.Contains(out, pages[4].Title) || !strings.Contains(out, "Alice") || strings.Contains(out, pages[0].Title) {
		t.Fatal("ledger should show only the page that is home")
	}
	if !strings.Contains(Render("api/live"), `"story":{"pages":[null,null,null,null,{`) {
		t.Fatal("live api should carry the story")
	}
}

func TestDiggingIntoACampFindsItsPage(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	c := campSpecs[0]
	if deepTileAt(c.X+c.Half, c.Y) != DeepPlanks || deepTileAt(c.X, c.Y) != DeepAir {
		t.Fatal("camp room is not carved")
	}
	wx, wy := c.X-c.Half, c.Y // the plank wall on the west side of the room
	DeepEdit(cross(cur), strconv.Itoa(wx)+","+strconv.Itoa(wy)+",0")
	if unlocked[numRuins] == nil || unlocked[numRuins].By[0] != alice {
		t.Fatal("breaking into the camp should find its page")
	}
}

func TestHeartseedVote(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	mustAbort(t, "still asleep", func() { ChooseFate(cross(cur), "wake") })
	now := time.Now()
	for i := 0; i < numPages; i++ {
		unlockPage(i, []address{alice}, now)
	}
	if heartseedOpen.IsZero() {
		t.Fatal("all pages home should wake the Heartseed")
	}
	mustAbort(t, "choose", func() { ChooseFate(cross(cur), "maybe") })
	ChooseFate(cross(cur), "wake")
	ChooseFate(cross(cur), "free") // changing your mind replaces the vote
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	ChooseFate(cross(cur), "free")
	eq(t, "free votes", int64(fateTally[FateFree]), 2)
	eq(t, "wake votes", int64(fateTally[FateWake]), 0)
	if f, _ := fateNow(now); f != FateNone {
		t.Fatal("the vote should still be open")
	}
	if f, _ := fateNow(now.Add(VoteWindow + time.Minute)); f != FateFree {
		t.Fatal("free should win after the window")
	}
	if !strings.Contains(Render("ledger"), "Free the Keepers") {
		t.Fatal("ledger should offer the vote")
	}
}
