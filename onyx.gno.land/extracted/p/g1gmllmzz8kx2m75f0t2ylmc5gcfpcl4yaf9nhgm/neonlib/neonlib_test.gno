package neonlib

import "testing"

func TestTiers(t *testing.T) {
	counts := map[int]int{}
	for id := 0; id < NumDistricts; id++ {
		counts[Tier(id)]++
	}
	if counts[3] != 4 || counts[2] != 12 || counts[1] != 20 {
		t.Fatalf("unexpected tier distribution: %v", counts)
	}
	if Tier(14) != 3 || Tier(0) != 1 || Tier(7) != 2 {
		t.Fatalf("bad tier for known districts")
	}
}

func TestNames(t *testing.T) {
	if DistrictName(0) != "Chrome Bay" || DistrictName(35) != "Fluxport" || DistrictName(36) != "Nowhere" || DistrictName(-1) != "Nowhere" {
		t.Fatal("bad names")
	}
}

func TestAdjacency(t *testing.T) {
	if !Adjacent(0, 1) || !Adjacent(0, 6) || Adjacent(0, 7) || Adjacent(5, 6) || Adjacent(0, 0) || Adjacent(-1, 0) {
		t.Fatal("adjacency wrong")
	}
	if len(Neighbors(0)) != 2 || len(Neighbors(14)) != 4 || len(Neighbors(35)) != 2 || len(Neighbors(3)) != 3 {
		t.Fatal("neighbors wrong")
	}
	for _, n := range Neighbors(20) {
		if !Adjacent(20, n) {
			t.Fatal("neighbor not adjacent")
		}
	}
}

func TestYield(t *testing.T) {
	if Yield(1, 60) != 2 || Yield(3, 600) != 60 || Yield(2, 0) != 0 || Yield(2, -5) != 0 {
		t.Fatal("yield wrong")
	}
	if Yield(1, MaxAccrualSeconds*10) != Yield(1, MaxAccrualSeconds) {
		t.Fatal("yield not capped")
	}
}

func TestHeat(t *testing.T) {
	if Stars(0) != 0 || Stars(99) != 0 || Stars(100) != 1 || Stars(499) != 4 || Stars(9999) != 5 {
		t.Fatal("stars wrong")
	}
	if DecayHeat(100, 60) != 90 || DecayHeat(100, 0) != 100 || DecayHeat(50, 3600) != 0 || DecayHeat(10, -1) != 10 {
		t.Fatal("decay wrong")
	}
	if AddHeat(490, 50) != MaxHeat || AddHeat(10, 5) != 15 {
		t.Fatal("addheat wrong")
	}
}

func TestOdds(t *testing.T) {
	j, ok := GetJob(0)
	if !ok || j.Name != "Pickpocket Run" {
		t.Fatal("job 0")
	}
	if _, ok := GetJob(NumJobs()); ok {
		t.Fatal("job out of range should fail")
	}
	if _, ok := GetJob(-1); ok {
		t.Fatal("negative job should fail")
	}
	if HeistOdds(j, 0, 0, 0, 0) != 85 {
		t.Fatal("base odds")
	}
	if HeistOdds(j, 10, 10, 50, 0) != 95 {
		t.Fatal("odds cap")
	}
	v, _ := GetJob(3)
	if HeistOdds(v, 0, 0, 0, 5) != 5 {
		t.Fatal("odds floor")
	}
	if HeistOdds(v, 5, 4, 3, 1) != 30+14+3-8 {
		t.Fatal("odds mix")
	}
	if Cooldown(100, 0) != 100 || Cooldown(100, 4) != 200 {
		t.Fatal("cooldown")
	}
	if AttackOdds(0, 0, 0) != 50 || AttackOdds(1000, 0, 0) != 85 || AttackOdds(0, 1000, 0) != 10 {
		t.Fatal("attack odds")
	}
	if StealOdds(0) != 65 || StealOdds(5) != 30 {
		t.Fatal("steal odds")
	}
	if ClaimCost(3) != 600 || AttackCost(2) != 300 || ScrapValue(5, 5) != 200 {
		t.Fatal("costs")
	}
}

func TestRandDeterministic(t *testing.T) {
	a := NewRand(Seed("onyx-1", 10, 99, "g1abc", 1))
	b := NewRand(Seed("onyx-1", 10, 99, "g1abc", 1))
	c := NewRand(Seed("onyx-1", 10, 99, "g1abc", 2))
	x, y, z := a.Uint64(), b.Uint64(), c.Uint64()
	if x != y {
		t.Fatal("same seed must give same stream")
	}
	if x == z {
		t.Fatal("different nonce should differ")
	}
	if a.Uint64() == x {
		t.Fatal("stream should advance")
	}
}

func TestRandDistribution(t *testing.T) {
	r := NewRand("dist")
	hits := 0
	for i := 0; i < 2000; i++ {
		if r.Roll(30) {
			hits++
		}
		v := r.Range(5, 9)
		if v < 5 || v > 9 {
			t.Fatal("range out of bounds")
		}
	}
	if hits < 480 || hits > 720 {
		t.Fatalf("roll(30) distribution off: %d/2000", hits)
	}
	if r.Range(7, 7) != 7 || r.Range(9, 3) != 9 {
		t.Fatal("degenerate range")
	}
	defer func() {
		if recover() == nil {
			t.Fatal("Intn(0) should panic")
		}
	}()
	r.Intn(0)
}

func TestGenCar(t *testing.T) {
	r := NewRand("cars")
	for i := 0; i < 200; i++ {
		c := GenCar(r, false)
		if c.Speed < 1 || c.Speed > 10 || c.Armor < 1 || c.Armor > 10 || c.Model == "" {
			t.Fatalf("bad car %v", c)
		}
		k := GenCar(r, true)
		if k.Speed < 4 || k.Armor < 4 {
			t.Fatalf("crafted below floor %v", k)
		}
	}
	if Rarity(20) != "Legendary" || Rarity(15) != "Epic" || Rarity(11) != "Rare" || Rarity(2) != "Common" {
		t.Fatal("rarity")
	}
}

func TestValidation(t *testing.T) {
	good := []string{"Vex", "Night Owls", "a_b-c", "ABCDEFGHIJKLMNOP"}
	bad := []string{"", "ab", " lead", "trail ", "has*star", "[link](x)", "ABCDEFGHIJKLMNOPQ", "quote\""}
	for _, s := range good {
		if !ValidName(s) {
			t.Fatalf("should be valid: %q", s)
		}
	}
	for _, s := range bad {
		if ValidName(s) {
			t.Fatalf("should be invalid: %q", s)
		}
	}
	if !ValidTag("OWL") || !ValidTag("V8") || ValidTag("owl") || ValidTag("A") || ValidTag("TOOLONG") {
		t.Fatal("tags")
	}
	if Clamp(5, 1, 3) != 3 || Clamp(-5, 1, 3) != 1 || Clamp(2, 1, 3) != 2 {
		t.Fatal("clamp")
	}
}
