package glossy

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strings"
	"testing"
)

type goldenLook struct {
	l    Look
	want string
}

var moods = []string{"happy", "flat", "sad", "asleep", "ghost"}

func ser(list []part) string {
	var b strings.Builder
	for _, z := range list {
		b.WriteString(z.d + "|" + z.f + "|" + z.s + "|" + z.w + "\n")
	}
	return b.String()
}

func sha(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

func toneSet(t int) string {
	var b strings.Builder
	for i := 0; i < Variants; i++ {
		b.WriteString(ser(onTone(hatParts[i], t)))
		b.WriteString(ser(onTone(outfitParts[i], t)))
	}
	return b.String()
}

func checkSVG(t *testing.T, s, what string) {
	t.Helper()
	if !strings.HasPrefix(s, `<svg xmlns="http://www.w3.org/2000/svg"`) || !strings.HasSuffix(s, "</svg>") {
		t.Fatalf("%s: not a complete svg", what)
	}
	if strings.Contains(s, "NaN") || strings.Contains(s, "undefined") || strings.Contains(s, "Inf") {
		t.Fatalf("%s: bad number in svg", what)
	}
	if strings.Count(s, `"`)%2 != 0 {
		t.Fatalf("%s: unbalanced quotes", what)
	}
	if strings.Count(s, "<g") != strings.Count(s, "</g>") {
		t.Fatalf("%s: unbalanced groups", what)
	}
	if len(s) > 8192 {
		t.Fatalf("%s: %d bytes, over 8 KB", what, len(s))
	}
}

func TestEveryToneAndMoodIsValid(t *testing.T) {
	picks := []int{0, 1, 4, 6, 10}
	for tone := 0; tone < Tones; tone++ {
		for _, p := range picks {
			for _, m := range moods {
				l := Look{tone, p, (p + 3) % Variants, (p + 7) % Variants}
				checkSVG(t, SVG(l, m, 200), ToneName(tone)+"/"+m)
			}
		}
	}
}

func TestEveryPartIsValid(t *testing.T) {
	for i := 0; i < Variants; i++ {
		for _, m := range moods {
			checkSVG(t, SVG(Look{3, i, i, i}, m, 120), "part "+m)
		}
	}
}

func TestIdsDifferPerLookAndMood(t *testing.T) {
	seen := map[string]Look{}
	for tone := 0; tone < Tones; tone++ {
		for i := 0; i < Variants; i++ {
			for _, l := range []Look{{tone, i, 0, 0}, {tone, 0, i, 0}, {tone, 0, 0, i}} {
				id := uid(l, "happy")
				if prev, ok := seen[id]; ok && prev != l {
					t.Fatalf("id %s shared by two looks", id)
				}
				seen[id] = l
			}
		}
	}
	a := SVG(Look{0, 0, 0, 0}, "happy", 100)
	b := SVG(Look{1, 0, 0, 0}, "happy", 100)
	c := SVG(Look{0, 0, 0, 0}, "sad", 100)
	ia, ib, ic := uid(Look{0, 0, 0, 0}, "happy"), uid(Look{1, 0, 0, 0}, "happy"), uid(Look{0, 0, 0, 0}, "sad")
	if ia == ib || ia == ic {
		t.Fatal("ids collide")
	}
	if !strings.Contains(a, `id="`+ia+`b"`) || !strings.Contains(a, "url(#"+ia+"b)") || strings.Contains(a, ib) {
		t.Fatal("gradient ids not scoped to the look")
	}
	if !strings.Contains(b, `id="`+ib+`b"`) || !strings.Contains(c, `id="`+ic+`b"`) {
		t.Fatal("ids missing")
	}
}

func TestGhostUsesGhostPalette(t *testing.T) {
	g := SVG(Look{4, 0, 0, 1}, "ghost", 100)
	if !strings.Contains(g, ghost[1]) || strings.Contains(g, palette[4][1]) {
		t.Fatal("ghost keeps body colour")
	}
	if !strings.Contains(g, `stroke-dasharray="4 4"`) || !strings.Contains(g, `opacity=".7"`) {
		t.Fatal("ghost face missing")
	}
	if !strings.Contains(SVG(Look{0, 0, 0, 1}, "ghost", 100), `fill="#FF6FA3"`) {
		t.Fatal("ghost clothes are recoloured")
	}
}

func TestMoodsChangeTheFace(t *testing.T) {
	l := Look{4, 2, 3, 1}
	if !strings.Contains(SVG(l, "happy", 100), "M88 136Q100 148 112 136") {
		t.Fatal("happy smiles")
	}
	if !strings.Contains(SVG(l, "flat", 100), "M90 140H110") || !strings.Contains(SVG(l, "sad", 100), "M88 144Q100 134 112 144") {
		t.Fatal("hungry faces")
	}
	asleep := SVG(l, "asleep", 100)
	if !strings.Contains(asleep, "M64 112Q76 121 88 112") || strings.Contains(asleep, "M76 124 C58 112") {
		t.Fatal("asleep closes the eyes")
	}
	if !strings.Contains(SVG(l, "happy", 100), "M76 124 C58 112") {
		t.Fatal("heart eyes when awake")
	}
	if SVG(l, "bogus", 100) != SVG(l, "happy", 100) {
		t.Fatal("unknown mood is happy")
	}
}

func TestHatReplacesAntenna(t *testing.T) {
	if strings.Contains(SVG(Look{0, 0, 3, 0}, "happy", 100), "M100 40C98") {
		t.Fatal("antenna under a hat")
	}
	if !strings.Contains(SVG(Look{0, 0, 0, 0}, "happy", 100), "M100 40C98") {
		t.Fatal("antenna missing")
	}
}

func TestOutOfRangeClamps(t *testing.T) {
	cases := []Look{{-5, -1, -9, -3}, {99, 99, 99, 99}, {12, 11, 11, 11}}
	for _, l := range cases {
		for _, m := range moods {
			checkSVG(t, SVG(l, m, -10), "clamp")
			checkSVG(t, SVG(l, m, 1<<30), "clamp")
		}
	}
	if SVG(Look{99, 99, 99, 99}, "happy", 100) != SVG(Look{11, 10, 10, 10}, "happy", 100) {
		t.Fatal("high indices clamp to the last variant")
	}
	if SVG(Look{-1, -1, -1, -1}, "happy", 100) != SVG(Look{0, 0, 0, 0}, "happy", 100) {
		t.Fatal("negative indices clamp to zero")
	}
	if !strings.Contains(SVG(Look{}, "happy", 0), `width="240"`) || !strings.Contains(SVG(Look{}, "happy", 1<<30), `width="1024"`) {
		t.Fatal("size clamp")
	}
}

func TestDataURI(t *testing.T) {
	l := Look{2, 5, 7, 9}
	u := DataURI(l, "sad", 64)
	const pre = "data:image/svg+xml;base64,"
	if !strings.HasPrefix(u, pre) {
		t.Fatal("prefix")
	}
	raw, err := base64.StdEncoding.DecodeString(u[len(pre):])
	if err != nil || string(raw) != SVG(l, "sad", 64) {
		t.Fatal("payload")
	}
}

func TestContrastMatchesRust(t *testing.T) {
	cases := []struct {
		tone     int
		in, want string
	}{
		{0, "#FF6FA3", "#3D5BA9"},
		{0, "#E2508E", "#3D5BA9"},
		{5, "#FF6FA3", "#FF6FA3"},
		{0, "#3F6AD8", "#3F6AD8"},
		{0, "#FFFFFF", "#FFFFFF"},
		{0, "none", "none"},
		{2, "#FFD84D", "#E2508E"},
		{5, "#A78BFA", "#F2A93B"},
		{4, "#3F6AD8", "#E2508E"},
		{11, "#3F6AD8", "#FFD84D"},
	}
	for _, c := range cases {
		if got := contrast(c.tone, c.in); got != c.want {
			t.Fatalf("contrast(%d, %s) = %s, want %s", c.tone, c.in, got, c.want)
		}
	}
	s := SVG(Look{0, 0, 0, 1}, "happy", 100)
	if !strings.Contains(s, "#3D5BA9") || strings.Contains(s, `fill="#FF6FA3"`) {
		t.Fatal("pink scarf on pink is navy")
	}
}

func TestGoldenMatchesTypeScript(t *testing.T) {
	var eyesAll strings.Builder
	for i := 0; i < Variants; i++ {
		eyesAll.WriteString(ser(eyeParts[i]))
	}
	if sha(eyesAll.String()) != goldenEyes {
		t.Fatal("eyes differ from glossyParts.ts")
	}
	if sha(toneSet(-1)) != goldenGhost {
		t.Fatal("raw hats/outfits differ from glossyParts.ts")
	}
	for tone := 0; tone < Tones; tone++ {
		if sha(toneSet(tone)) != goldenTones[tone] {
			t.Fatalf("onTone differs from glossyParts.ts for %s", ToneName(tone))
		}
	}
	for _, g := range goldenLooks {
		got := ser(eyeParts[g.l.Eyes]) + ser(onTone(hatParts[g.l.Hat], g.l.Tone)) + ser(onTone(outfitParts[g.l.Outfit], g.l.Tone))
		if got != g.want {
			t.Fatalf("look %v differs from glossyParts.ts", g.l)
		}
		s := SVG(g.l, "happy", 100)
		for _, line := range strings.Split(strings.TrimSpace(g.want), "\n") {
			if !strings.Contains(s, `d="`+strings.Split(line, "|")[0]+`"`) {
				t.Fatalf("look %v: svg is missing a path", g.l)
			}
		}
	}
}
