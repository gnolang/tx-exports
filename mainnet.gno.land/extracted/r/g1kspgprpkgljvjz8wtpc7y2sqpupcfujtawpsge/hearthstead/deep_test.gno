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

	// The landing at the foot of the ladder is open floor; the rim is bedrock.
	if deepTileAt(DeepSpawnX, DeepSpawnY) != DeepAir || deepTileAt(DeepSpawnX-1, DeepSpawnY-1) != DeepAir {
		t.Fatal("the ladder landing should be open floor")
	}
	if deepTileAt(DeepSpawnX, DeepH-1) != DeepBedrock || deepTileAt(0, 0) != DeepBedrock {
		t.Fatal("the rim must be unbreakable bedrock")
	}

	// Find natural stone near the ladder, dig it, and place planks and a torch in one batch.
	stoneX, stoneY := -1, -1
	for y := DeepSpawnY - 12; y < DeepH-2 && stoneX < 0; y++ {
		for x := DeepSpawnX - 12; x < DeepSpawnX+12; x++ {
			if deepTileAt(x, y) == DeepStone {
				stoneX, stoneY = x, y
				break
			}
		}
	}
	if stoneX < 0 {
		t.Fatal("no stone near the ladder")
	}
	w0 := villagers[alice].Res[Wood]
	s0 := villagers[alice].Res[Stone]
	edits := strconv.Itoa(stoneX) + "," + strconv.Itoa(stoneY) + ",0;" +
		"47,87," + strconv.Itoa(DeepPlanks) + ";" +
		"49,87," + strconv.Itoa(DeepTorch)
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
	DeepEdit(cross(cur), "47,87,0;49,87,0")
	if villagers[alice].Res[Wood] != w0 {
		t.Fatalf("expected exact wood refund %d, got %d", w0, villagers[alice].Res[Wood])
	}

	// Bedrock cannot be broken
	mustAbort(t, "bedrock", func() {
		DeepEdit(cross(cur), "48,"+strconv.Itoa(DeepH-1)+",0")
	})

	// Ores cannot be placed directly
	mustAbort(t, "cannot be placed", func() {
		DeepEdit(cross(cur), "47,87,"+strconv.Itoa(DeepGold))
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
	DeepSlay(cross(cur), MobWisp)
	DeepSlay(cross(cur), MobRootling)
	DeepSlay(cross(cur), MobWarden)
	if villagers[alice].Res[Gold] != g0+10 {
		t.Fatalf("expected +10 gold from 3 monsters, got +%d", villagers[alice].Res[Gold]-g0)
	}
	if villagers[alice].Iron != i0+5 {
		t.Fatalf("expected +5 iron from rootling+warden, got +%d", villagers[alice].Iron-i0)
	}
	for k := 3; k < MaxDeepKills; k++ {
		DeepSlay(cross(cur), MobWisp)
	}
	mustAbort(t, "creature bounty", func() {
		DeepSlay(cross(cur), MobWisp)
	})
}
