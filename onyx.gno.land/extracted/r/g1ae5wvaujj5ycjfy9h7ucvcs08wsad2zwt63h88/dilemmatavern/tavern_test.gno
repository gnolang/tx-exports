package dilemmatavern

import (
	"crypto/bech32"
	"strconv"
	"strings"
	"testing"
)

func testAddress(name string) address {
	raw := []byte("____________________")
	copy(raw[:], name)
	converted, err := bech32.ConvertBits(raw, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

func aborts(fn func()) bool {
	return revive(fn) != nil
}

func total(v []int) int {
	t := 0
	for _, x := range v {
		t += x
	}
	return t
}

func checkInvariants(t *testing.T) {
	t.Helper()
	n := len(living)
	matrix := currentMatrix()
	if len(shares) != n || len(matrix) != n {
		t.Fatalf("misaligned state: living %d shares %d matrix %d", n, len(shares), len(matrix))
	}
	for i := 0; i < n; i++ {
		if len(matrix[i]) != n {
			t.Fatalf("matrix row %d has %d columns", i, len(matrix[i]))
		}
		if species[living[i]].Died != -1 {
			t.Fatalf("living species %d is marked dead", living[i])
		}
	}
	if n < 1 || n > MaxLiving {
		t.Fatalf("living count %d out of bounds", n)
	}
	if total(shares) != 10000 {
		t.Fatalf("shares sum to %d", total(shares))
	}
	seen := map[string]bool{}
	for _, id := range living {
		code := species[id].Code
		if seen[code] {
			t.Fatalf("duplicate living code %s", code)
		}
		seen[code] = true
	}
}

var clock int64 = 1000

func pour(cur realm, t *testing.T) int {
	t.Helper()
	clock += MinBlocksPerEpoch
	testing.SetHeight(clock)
	return Advance(cross(cur))
}

func TestInitialState(cur realm, t *testing.T) {
	checkInvariants(t)
	if len(living) != 7 || epoch != 0 || season != 1 {
		t.Fatalf("unexpected initial state: %d living, epoch %d, season %d", len(living), epoch, season)
	}
	home := Render("")
	for _, want := range []string{"Dilemma Tavern", "Tit for Tat", "Season 1: Classic", "Population"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render is missing %q", want)
		}
	}
}

func TestAdvanceRespectsCooldown(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testAddress("alice")))
	got := pour(cur, t)
	if got != 1 {
		t.Fatalf("expected epoch 1, got %d", got)
	}
	testing.SetHeight(clock + MinBlocksPerEpoch - 1)
	if !aborts(func() { Advance(cross(cur)) }) {
		t.Fatalf("advance without waiting must abort")
	}
	checkInvariants(t)
}

func TestForkAndRateLimit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testAddress("bob")))
	before := len(living)
	id := Fork(cross(cur), 1, "Suspicious", 0, "D", -1, -1)
	if len(living) != before+1 {
		t.Fatalf("fork should add a living strategy")
	}
	k := len(living) - 1
	if living[k] != id || shares[k] != EntryBP {
		t.Fatalf("entrant should hold the seed share, got %d", shares[k])
	}
	checkInvariants(t)
	if !aborts(func() { Fork(cross(cur), 1, "Another", 1, "C", -1, -1) }) {
		t.Fatalf("a second entry in the same epoch must abort")
	}
	page := Render("species/" + strconv.Itoa(id))
	if !strings.Contains(page, "Suspicious <- Tit for Tat") {
		t.Fatalf("lineage missing from species page")
	}
	if !strings.Contains(page, "Alive with") {
		t.Fatalf("living species page should show head to head scores")
	}
}

func TestRejectedEntries(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testAddress("carol")))
	pour(cur, t)
	testing.SetRealm(testing.NewUserRealm(testAddress("carol")))
	if !aborts(func() { Register(cross(cur), "Bad", "X00") }) {
		t.Fatalf("invalid code must abort")
	}
	if !aborts(func() { Register(cross(cur), "pipe|name", "D00") }) {
		t.Fatalf("invalid name must abort")
	}
	if !aborts(func() { Register(cross(cur), "Clone", "D00") }) {
		t.Fatalf("duplicate of a living strategy must abort")
	}
	if !aborts(func() { Fork(cross(cur), 9999, "Ghost", 0, "", -1, -1) }) {
		t.Fatalf("unknown parent must abort")
	}
	if !aborts(func() { Fork(cross(cur), 0, "Bad State", 7, "", -1, -1) }) {
		t.Fatalf("out of range state must abort")
	}
	checkInvariants(t)
}

func TestPopulationCapEvictsWeakest(cur realm, t *testing.T) {
	codes := []string{}
	for _, a := range []string{"C", "D"} {
		for _, b := range []string{"C", "D"} {
			for _, n1 := range []string{"0", "1"} {
				for _, n2 := range []string{"0", "1"} {
					for _, n3 := range []string{"0", "1"} {
						codes = append(codes, a+n1+n2+b+n3+n1)
					}
				}
			}
		}
	}
	added := 0
	for i, code := range codes {
		if added >= 10 {
			break
		}
		who := "patron" + strconv.Itoa(i)
		testing.SetRealm(testing.NewUserRealm(testAddress(who)))
		dup := false
		for _, id := range living {
			if species[id].Code == code {
				dup = true
			}
		}
		if dup {
			continue
		}
		Register(cross(cur), "Entry "+strconv.Itoa(i), code)
		added++
		checkInvariants(t)
	}
	if len(living) != MaxLiving {
		t.Fatalf("population should sit at the cap, got %d", len(living))
	}
	extinct := 0
	for _, sp := range species {
		if sp.Died >= 0 {
			extinct++
		}
	}
	if extinct == 0 {
		t.Fatalf("someone should have been shown the door")
	}
}

func TestSeasonRollover(cur realm, t *testing.T) {
	startSeason := season
	for i := 0; i < EpochsPerSeason+2; i++ {
		testing.SetRealm(testing.NewUserRealm(testAddress("barkeep")))
		pour(cur, t)
		checkInvariants(t)
	}
	if season != startSeason+1 {
		t.Fatalf("season should have rolled over, still %d", season)
	}
	if len(hall) != 1 {
		t.Fatalf("hall of fame should hold one champion, has %d", len(hall))
	}
	if currentParams().Rounds != 1 || currentSeasonName() != "Last Call" {
		t.Fatalf("new season rules not applied: %s %d", currentSeasonName(), currentParams().Rounds)
	}
	hallPage := Render("hall")
	if !strings.Contains(hallPage, species[hall[0].Species].Name) {
		t.Fatalf("champion missing from hall page")
	}
	if barkeeps[testAddress("barkeep").String()] < EpochsPerSeason {
		t.Fatalf("barkeep credit not recorded")
	}
}

func TestLongRunKeepsInvariants(cur realm, t *testing.T) {
	for i := 0; i < 60; i++ {
		testing.SetRealm(testing.NewUserRealm(testAddress("long")))
		pour(cur, t)
		checkInvariants(t)
	}
	if len(hall) < 5 {
		t.Fatalf("expected several crowned seasons, got %d", len(hall))
	}
}

func TestRenderPaths(cur realm, t *testing.T) {
	for _, path := range []string{"", "/", "rules", "hall", "species/0", "species/1"} {
		out := Render(path)
		if len(out) < 20 || !strings.HasPrefix(out, "#") {
			t.Fatalf("render %q looks wrong", path)
		}
	}
	if !strings.Contains(Render("species/99999"), "Unknown") {
		t.Fatalf("unknown species should say so")
	}
	if !strings.Contains(Render("nope"), "Not found") {
		t.Fatalf("unknown path should say so")
	}
}

func TestStoryOfThreeSeasons(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testAddress("story")))
	for i := 0; i < 3*EpochsPerSeason; i++ {
		pour(cur, t)
		checkInvariants(t)
	}
	if len(hall) != 3 {
		t.Fatalf("expected three crowned seasons, got %d", len(hall))
	}
	want := []string{"Grim Trigger", "Always Defect", "Tit for Tat"}
	for i, name := range want {
		got := species[hall[i].Species].Name
		if got != name {
			t.Fatalf("season %d champion: got %s want %s", i+1, got, name)
		}
	}
	if hall[1].ShareBP != 10000 || hall[2].ShareBP != 10000 {
		t.Fatalf("seasons two and three should end in monocultures, got %d and %d", hall[1].ShareBP, hall[2].ShareBP)
	}
	strangers := 0
	for _, sp := range species {
		if sp.Creator == tavernCreatorTag && sp.Born > 0 {
			strangers++
		}
	}
	if strangers != 3 {
		t.Fatalf("expected one stranger per season change, got %d", strangers)
	}
}

func TestStrangerBringsBackDefectors(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testAddress("stranger")))
	for i := 0; i < EpochsPerSeason; i++ {
		pour(cur, t)
	}
	found := false
	for _, id := range living {
		if species[id].Name == "Always Defect" && species[id].Born == EpochsPerSeason {
			found = true
		}
	}
	if !found {
		t.Fatalf("always defect should walk in as the season two stranger")
	}
}

func TestPluralWording(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(testAddress("plural")))
	pour(cur, t)
	hallPage := Render("hall")
	if strings.Contains(hallPage, "1 rounds") || !strings.Contains(hallPage, "1 round") {
		t.Fatalf("singular barkeep count should read 1 round")
	}
	if plural(1, "block", "blocks") != "block" || plural(2, "block", "blocks") != "blocks" || plural(0, "block", "blocks") != "blocks" {
		t.Fatalf("plural helper is wrong")
	}
}
