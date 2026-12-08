package hearthstead

import "testing"

func TestWorldIsDeterministicAndVaried(t *testing.T) {
	var count [numTerrain]int
	for y := 0; y < WorldH; y++ {
		for x := 0; x < WorldW; x++ {
			k := terrainAt(x, y)
			if k != terrainAt(x, y) {
				t.Fatal("terrain not deterministic")
			}
			count[k]++
		}
	}
	total := WorldW * WorldH
	pct := func(k int) int { return count[k] * 100 / total }
	println("WORLD grass", pct(TGrass), "forest", pct(TForest), "mountain", pct(TMountain), "water", pct(TWater), "sand", pct(TSand), "meadow", pct(TFlowers))
	if pct(TGrass)+pct(TFlowers) < 25 || pct(TForest) < 8 || pct(TMountain) < 2 || pct(TWater) < 8 || pct(TWater) > 45 {
		t.Fatal("world mix out of range")
	}
	if terrainAt(-1, 5) != TWater || terrainAt(WorldW, 5) != TWater {
		t.Fatal("outside the world should be sea")
	}
}

func TestSpawnPoints(t *testing.T) {
	seen := map[int]bool{}
	repeats := 0
	for n := 0; n < 60; n++ {
		x, y := spawnPoint(n)
		if t := terrainAt(x, y); t != TGrass && t != TFlowers {
			t2 := terrainNames[t]
			panic("spawn on " + t2)
		}
		key := y*WorldW + x
		if seen[key] {
			repeats++
		}
		seen[key] = true
	}
	if repeats > 3 {
		t.Fatalf("%d of 60 arrivals landed on an earlier arrival's tile", repeats)
	}
	// The 5000th arrival still lands on grass, inside the world.
	x, y := spawnPoint(5000)
	if !inWorld(x, y) || !walkable(terrainAt(x, y)) {
		t.Fatal("late spawn is off the map")
	}
	if isqrt(0) != 0 || isqrt(15) != 3 || isqrt(16) != 4 {
		t.Fatal("isqrt")
	}
}

func TestGasJoinLate(t *testing.T) { spawnPoint(5000) }

func TestFloorDiv(t *testing.T) {
	cases := [][3]int{{7, 2, 3}, {-7, 2, -4}, {-8, 2, -4}, {0, 5, 0}, {-1, 16, -1}}
	for _, c := range cases {
		if floorDiv(c[0], c[1]) != c[2] {
			t.Fatalf("floorDiv(%d,%d)", c[0], c[1])
		}
	}
}

func TestBatchTerrainMatchesTerrainAt(t *testing.T) {
	origins := [][2]int{{0, 0}, {56, 59}, {112, 118}, {13, 27}, {71, 43}}
	for _, o := range origins {
		var terr [ViewH][ViewW]int
		var used [numTerrain]bool
		fillViewTerrain(o[0], o[1], &terr, &used)
		for r := 0; r < ViewH; r++ {
			for c := 0; c < ViewW; c++ {
				want := terrainAt(o[0]+c, o[1]+r)
				if terr[r][c] != want {
					t.Fatalf("origin (%d,%d) tile (%d,%d): batch got %d, terrainAt got %d", o[0], o[1], o[0]+c, o[1]+r, terr[r][c], want)
				}
				if !used[want] {
					t.Fatalf("used[%d] not marked true", want)
				}
			}
		}
	}
	// Centre of the world must be habitable grass or meadow.
	if ct := terrainAt(WorldW/2, WorldH/2); ct != TGrass && ct != TFlowers {
		t.Fatalf("world centre should be habitable grass/meadow, got %s", terrainNames[ct])
	}
}

// TestPrintWorld prints the world as letters for a quick look.
func TestPrintWorld(t *testing.T) {
	chars := [numTerrain]byte{'.', 'T', '^', '~', ':', '*'}
	for y := 0; y < WorldH; y += 2 {
		row := make([]byte, 0, WorldW/2)
		for x := 0; x < WorldW; x += 2 {
			row = append(row, chars[terrainAt(x, y)])
		}
		println("WMAP " + string(row))
	}
}
