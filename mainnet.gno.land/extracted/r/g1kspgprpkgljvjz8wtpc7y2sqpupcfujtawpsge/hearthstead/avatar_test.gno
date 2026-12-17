package hearthstead

import "testing"

func TestEveryLookAssembles(t *testing.T) {
	for hair := 0; hair < numHairStyles; hair++ {
		for hat := 0; hat < numHats; hat++ {
			for tool := 0; tool < numTools; tool++ {
				l := Look{Hair: hair, Hat: hat, Tool: tool, Gloves: hat % 3}
				rows := avatarRows(l)
				cols := avatarColors(l, false)
				if len(rows) != 16 {
					t.Fatal("avatar must have 16 rows")
				}
				for y, row := range rows {
					if len(row) != 16 {
						t.Fatalf("hair %d hat %d tool %d: row %d has %d columns", hair, hat, tool, y, len(row))
					}
					for x := 0; x < 16; x++ {
						c := row[x]
						if c == '.' {
							continue
						}
						if cols[c] == "" {
							t.Fatalf("hair %d hat %d tool %d: no colour for %q", hair, hat, tool, string(c))
						}
					}
				}
			}
		}
	}
	// Regression: crowns and wizard hat must not recolour steel tool blades ('Y').
	for _, hat := range []int{4, 5, 6} {
		cols := avatarColors(Look{Hat: hat, Tool: 1}, false)
		if cols['Y'] != "#cfd8dc" {
			t.Fatalf("hat %d recoloured tool blade to %s", hat, cols['Y'])
		}
		if cols['C'] != avatarHex(4, hat) {
			t.Fatalf("hat %d accent colour wrong: %s", hat, cols['C'])
		}
	}
	if len(avatarOptions(0)) != numSkins || len(avatarOptions(1)) != numHairStyles || len(avatarOptions(2)) != numHairColors ||
		len(avatarOptions(3)) != numClothColors || len(avatarOptions(4)) != numHats || len(avatarOptions(5)) != numGloves || len(avatarOptions(6)) != numTools {
		t.Fatal("option lists out of step with counts")
	}
}

func TestSetLook(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	SetLook(cross(cur), 2, 3, 1, 4, 5, 1, 1, 2) // free items
	v, _ := GetVillager(alice)
	if v.Look.Skin != 2 || v.Look.Hat != 1 || v.Look.Tool != 2 {
		t.Fatal("look not saved")
	}
	mustAbort(t, "skin must be between", func() { SetLook(cross(cur), 9, 0, 0, 0, 0, 0, 0, 0) })
	mustAbort(t, "hat must be between", func() { SetLook(cross(cur), 0, 0, 0, 0, 0, -1, 0, 0) })

	// The wizard hat costs 50 gold, once.
	mustAbort(t, "costs 50 gold", func() { SetLook(cross(cur), 0, 0, 0, 0, 0, 4, 0, 0) })
	give(alice, Bundle{Gold: 100})
	gold := villagers[alice].Res[Gold]
	SetLook(cross(cur), 0, 0, 0, 0, 0, 4, 0, 0)
	eq(t, "paid for the hat", villagers[alice].Res[Gold], gold-50)
	eq(t, "cosmetic gold in treasury", treasury[Gold], 50)
	SetLook(cross(cur), 0, 0, 0, 0, 0, 1, 0, 0)
	SetLook(cross(cur), 0, 0, 0, 0, 0, 4, 0, 0) // wearing it again is free
	eq(t, "no second charge", villagers[alice].Res[Gold], gold-50)

	// Crowns need a rank.
	mustAbort(t, "needs the rank Builder", func() { SetLook(cross(cur), 0, 0, 0, 0, 0, 5, 0, 0) })
	villagers[alice].Rep = 50
	SetLook(cross(cur), 0, 0, 0, 0, 0, 5, 0, 0)
	mustAbort(t, "needs the rank Elder", func() { SetLook(cross(cur), 0, 0, 0, 0, 0, 6, 0, 0) })
	noNegatives(t)
}

func TestDressAndGrammar(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	give(alice, Bundle{Gold: 100})
	// Human-readable names (case-insensitive) + numeric fallback.
	Dress(cross(cur), "Tan", "Spiky", "Red", "Green", "Navy", "Wizard Hat", "Golden Gloves", "Axe")
	v, _ := GetVillager(alice)
	if v.Look.Skin != 1 || v.Look.Hair != 3 || v.Look.Hat != 4 || v.Look.Gloves != 2 || v.Look.Tool != 1 {
		t.Fatalf("Dress did not apply expected indices: %+v", v.Look)
	}
	eq(t, "wizard hat + golden gloves cost 80 gold", v.Res[Gold], 105-80)
	// Article grammar check: "carrying an axe" (not "carrying a axe").
	txt := lookText(v.Look)
	if txt == "" || !containsSub(txt, "carrying an axe") {
		t.Fatalf("expected 'carrying an axe', got %q", txt)
	}
	// Numeric fallback still works.
	Dress(cross(cur), "0", "0", "0", "0", "0", "1", "0", "2")
	v2, _ := GetVillager(alice)
	if v2.Look.Hat != 1 || v2.Look.Tool != 2 || !containsSub(lookText(v2.Look), "carrying a pickaxe") {
		t.Fatalf("numeric fallback or consonant article failed: %q", lookText(v2.Look))
	}
	mustAbort(t, "unknown hat", func() {
		Dress(cross(cur), "light", "short", "brown", "blue", "navy", "spaceship", "none", "axe")
	})
}

func containsSub(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
