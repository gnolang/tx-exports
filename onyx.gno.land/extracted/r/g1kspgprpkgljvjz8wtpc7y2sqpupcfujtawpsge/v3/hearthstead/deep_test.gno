package hearthstead

import (
	"strconv"
	"strings"
	"testing"
)

func TestDeephollowGenAndBatchEdits(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")

	// Starter shelter exists cleanly at spawn (x=76..84, y=21..26)
	if deepTileAt(80, 26) != DeepPlanks || deepTileAt(80, 25) != DeepBench || deepTileAt(77, 24) != DeepTorch {
		t.Fatalf("starter shelter missing at spawn: floor=%d bench=%d torch=%d", deepTileAt(80, 26), deepTileAt(80, 25), deepTileAt(77, 24))
	}
	if deepTileAt(80, DeepH-1) != DeepBedrock {
		t.Fatal("bottom row must be unbreakable bedrock")
	}

	// Find a natural stone block below spawn and dig it + place a torch + planks in one batched tx
	stoneX, stoneY := 80, 35
	for y := 30; y < 60; y++ {
		if deepTileAt(80, y) == DeepStone {
			stoneX, stoneY = 80, y
			break
		}
	}
	w0 := villagers[alice].Res[Wood]
	s0 := villagers[alice].Res[Stone]
	edits := strconv.Itoa(stoneX) + "," + strconv.Itoa(stoneY) + ",0;" +
		"79,25," + strconv.Itoa(DeepPlanks) + ";" +
		"81,25," + strconv.Itoa(DeepTorch)
	n := DeepEdit(cross(cur), edits)
	if n != 3 {
		t.Fatalf("expected 3 edits applied, got %d", n)
	}
	if deepTileAt(stoneX, stoneY) != DeepAir {
		t.Fatal("mined stone should become air")
	}
	if villagers[alice].Res[Stone] != s0+1 {
		t.Fatalf("expected +1 stone from mining, got %d -> %d", s0, villagers[alice].Res[Stone])
	}
	if villagers[alice].Res[Wood] != w0-2 {
		t.Fatalf("expected -2 wood for planks+torch, got %d -> %d", w0, villagers[alice].Res[Wood])
	}

	// Breaking placed blocks gives exact refund (no infinite resource exploit)
	DeepEdit(cross(cur), "79,25,0;81,25,0")
	if villagers[alice].Res[Wood] != w0 {
		t.Fatalf("expected exact wood refund %d, got %d", w0, villagers[alice].Res[Wood])
	}

	// Bedrock cannot be broken
	mustAbort(t, "bedrock", func() {
		DeepEdit(cross(cur), "80,"+strconv.Itoa(DeepH-1)+",0")
	})

	// Ores cannot be placed directly
	mustAbort(t, "cannot be placed", func() {
		DeepEdit(cross(cur), "79,25,"+strconv.Itoa(DeepGold))
	})

	// API live exports deep edits array
	live := Render("api/live/Alice")
	if !strings.Contains(live, `"deep":[[`+strconv.Itoa(stoneX)+`,`+strconv.Itoa(stoneY)+`,0]]`) {
		t.Fatalf("api/live missing deep edit: %s", live)
	}
}

func TestDeepSlayBountyAndDailyCap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")

	g0 := villagers[alice].Res[Gold]
	i0 := villagers[alice].Iron
	DeepSlay(cross(cur), MobSlime)
	DeepSlay(cross(cur), MobShadow)
	DeepSlay(cross(cur), MobGolem)
	if villagers[alice].Res[Gold] != g0+10 {
		t.Fatalf("expected +10 gold from 3 monsters, got +%d", villagers[alice].Res[Gold]-g0)
	}
	if villagers[alice].Iron != i0+5 {
		t.Fatalf("expected +5 iron from shadow+golem, got +%d", villagers[alice].Iron-i0)
	}
	for k := 3; k < MaxDeepKills; k++ {
		DeepSlay(cross(cur), MobSlime)
	}
	mustAbort(t, "creature bounty", func() {
		DeepSlay(cross(cur), MobSlime)
	})
}
