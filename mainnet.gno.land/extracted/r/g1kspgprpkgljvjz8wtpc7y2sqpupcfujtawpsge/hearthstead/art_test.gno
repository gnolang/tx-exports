package hearthstead

import (
	"chain"
	"strings"
	"testing"
	"time"
)

func chainAddr(i int) address { return chain.PackageAddress("gno.land/r/test/v" + itoa(i)) }

// wellFormed checks that every element is closed in order and nothing is
// left empty, without a full XML parser.
func wellFormed(t *testing.T, what, svg string) {
	t.Helper()
	if !strings.HasPrefix(svg, "<svg ") || !strings.HasSuffix(svg, "</svg>") {
		t.Fatalf("%s: not an svg", what)
	}
	for _, bad := range []string{`fill=""`, `href="#"`, "NaN", `=" `, "<<", "%!"} {
		if strings.Contains(svg, bad) {
			t.Fatalf("%s: contains %q", what, bad)
		}
	}
	var stack []string
	for i := 0; i < len(svg); i++ {
		if svg[i] != '<' {
			continue
		}
		end := strings.Index(svg[i:], ">")
		if end < 0 {
			t.Fatalf("%s: unclosed tag", what)
		}
		tag := svg[i+1 : i+end]
		i += end
		switch {
		case strings.HasPrefix(tag, "/"):
			if len(stack) == 0 || stack[len(stack)-1] != tag[1:] {
				t.Fatalf("%s: unexpected </%s>", what, tag[1:])
			}
			stack = stack[:len(stack)-1]
		case strings.HasSuffix(tag, "/"):
		default:
			name := tag
			if sp := strings.Index(tag, " "); sp >= 0 {
				name = tag[:sp]
			}
			stack = append(stack, name)
		}
	}
	if len(stack) != 0 {
		t.Fatalf("%s: unclosed <%s>", what, stack[len(stack)-1])
	}
}

// A day of each season, at noon and at night, in every weather it can have.
func sampleTimes() []time.Time {
	var out []time.Time
	seen := map[int]bool{}
	base := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	for d := 0; d < 60 && len(seen) < 8; d++ {
		noon := base.Add(time.Duration(d) * 24 * time.Hour)
		k := seasonAt(noon)*2 + weatherFor(noon)%2
		if weatherFor(noon) == Snow {
			k = 8
		}
		if !seen[k] {
			seen[k] = true
			out = append(out, noon, noon.Add(10*time.Hour))
		}
	}
	return out
}

func busyTown(t *testing.T) (int, int) {
	reset()
	hx, hy := homeTile()
	x := hx - ViewW/2 + 1
	for k := 0; k < numKinds; k++ {
		buildNow(k, x+k%ViewW, hy-3+k/ViewW)
	}
	sites = append(sites, &Site{ID: 1, Kind: House, X: hx, Y: hy + 2, Need: kinds[House].Cost, Paid: Bundle{Wood: 20}, LastPay: time.Now()})
	for i := 0; i < 50; i++ {
		a := chainAddr(i)
		v := &Villager{Addr: a, Name: "v" + itoa(i), X: hx - 4 + i%9, Y: hy + 1 + i%3, Job: noJob, Look: Look{Hair: i % numHairStyles, Hat: i % numHats, Tool: i % numTools}}
		v.FromX, v.FromY = v.X, v.Y
		if i%4 == 0 { // some are walking
			v.FromX = v.X - 3
			v.ArriveAt = time.Now().Add(TravelPerTile)
			trackWalker(a)
		}
		indexVillager(v)
	}
	return hx, hy
}

func TestFocusVillagerAlwaysDrawn(t *testing.T) {
	hx, hy := busyTown(t)
	// Add a 51st villager beyond maxAvatarsInView=40 and focus them.
	extra := chainAddr(999)
	v := &Villager{Addr: extra, Name: "Late", X: hx, Y: hy, FromX: hx, FromY: hy, Job: noJob, Look: Look{Hat: 6, Tool: 2}}
	indexVillager(v)
	svg := mapSVGFocus(time.Now(), hx, hy, extra)
	wellFormed(t, "focused map", svg)
	if !strings.Contains(svg, `stroke="#ffeb3b"`) {
		t.Fatal("focused villager highlight ring missing")
	}
	if strings.Count(svg, `href="#av`) != maxAvatarsInView {
		t.Fatalf("expected %d avatars drawn with focus", maxAvatarsInView)
	}
}

func TestMapAcrossSeasonsAndWeather(t *testing.T) {
	hx, hy := busyTown(t)
	times := sampleTimes()
	if len(times) < 10 {
		t.Fatalf("only %d sample times; seasons or weather never vary", len(times))
	}
	weathers := map[int]bool{}
	for _, at := range times {
		weathers[weatherFor(at)] = true
		svg := mapSVG(at, hx, hy)
		what := at.Format("Jan 2 15h") + " " + weatherName(weatherFor(at))
		wellFormed(t, what, svg)
		if strings.Count(svg, `href="#av`) != maxAvatarsInView {
			t.Fatalf("%s: expected %d avatars drawn", what, maxAvatarsInView)
		}
		if !strings.Contains(svg, `href="#windmill"`) || !strings.Contains(svg, `href="#scaffold"`) {
			t.Fatalf("%s: buildings or site missing", what)
		}
	}
	if !weathers[Clear] || !weathers[Rain] || !weathers[Snow] {
		t.Fatal("expected clear, rainy and snowy days within two months")
	}
	// Every corner of the world draws.
	for _, c := range [][2]int{{0, 0}, {WorldW, 0}, {0, WorldH}, {WorldW, WorldH}} {
		wellFormed(t, "corner", mapSVG(time.Now(), clampX(c[0]), clampY(c[1])))
	}
	wellFormed(t, "minimap", minimapSVG(hx, hy))
	wellFormed(t, "wardrobe", wardrobeSVG())
	// Era 4 City + active festival + merchant wagon in view.
	level = 4
	festivalStart = time.Now().Add(-time.Hour)
	festivalEnd = time.Now().Add(12 * time.Hour)
	m := merchantOffer(time.Now())
	wellFormed(t, "city festival + merchant", mapSVGFocusTile(time.Now(), clampX(m.X), clampY(m.Y), "", hx, hy))
	for hat := 0; hat < numHats; hat++ {
		wellFormed(t, "avatar", avatarSVG(Look{Hat: hat, Hair: hat % numHairStyles, Tool: hat % numTools, Gloves: hat % numGloves}))
	}
}

func TestSpritesAreSquare(t *testing.T) {
	bp := baseColorMap()
	for _, name := range allSpriteNames() {
		rows := spriteRows(name)
		if len(rows) != 16 {
			t.Fatalf("sprite %s has %d rows", name, len(rows))
		}
		for i, r := range rows {
			if len(r) != 16 {
				t.Fatalf("sprite %s row %d has %d columns", name, i, len(r))
			}
			for j := 0; j < 16; j++ {
				if c := r[j]; c != '.' && bp[c] == "" {
					t.Fatalf("sprite %s uses %q, which has no colour", name, string(c))
				}
			}
		}
	}
	for k := 0; k < numKinds; k++ {
		if spriteRows(kindSpriteName(k)) == nil {
			t.Fatalf("%s has no sprite", kinds[k].Name)
		}
	}
}

// The tests below exist for their --- GAS lines. Compare each with
// TestGasSetup, which only builds the same town.

func crowd(n int) {
	hx, hy := WorldW/2, WorldH/2
	for i := 0; i < n; i++ {
		a := chainAddr(1000 + i)
		v := &Villager{Addr: a, Name: "c" + itoa(i), X: hx - 30 + i%60, Y: hy - 30 + (i/60)%60, Job: noJob, Rep: int64(i % 97)}
		v.FromX, v.FromY = v.X, v.Y
		indexVillager(v)
	}
}

func TestGasSetup(t *testing.T)    { busyTown(t); crowd(1000) }
func TestGasHome(t *testing.T)     { busyTown(t); crowd(1000); Render("") }
func TestGasMap(t *testing.T)      { busyTown(t); crowd(1000); Render("map/20/100") }
func TestGasWorld(t *testing.T)    { busyTown(t); crowd(1000); Render("world") }
func TestGasVillager(t *testing.T) { busyTown(t); crowd(1000); Render("v/c500") }
