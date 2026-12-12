package hearth_harmonist

import (
	"strings"
	"testing"
)

const emberReel = "72,76,79,76,77,76,74,72,74,79,74,71,72,0,76,0,79,81,79,76,77,76,74,72,74,71,74,79,76,72,0,0"

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	fn()
}

func TestCreateAndRead(cur realm, t *testing.T) {
	songs = nil
	id := CreateSong(cross(cur), "Ember Reel", 0, "major", 132, emberReel)
	if id != 1 || Count() != 1 {
		t.Fatalf("id=%d count=%d", id, Count())
	}
	s := songs[0]
	if len(s.Chords) != 8 || len(s.Bass) != 8 || len(s.Hash) != 64 {
		t.Fatalf("bad score shape: %+v", s)
	}
	if s.Cost > s.NaiveCost {
		t.Fatalf("optimal %d worse than naive %d", s.Cost, s.NaiveCost)
	}
	if s.Composer == "" {
		t.Fatalf("composer not recorded")
	}
	if j := SongJSON(1); !strings.Contains(j, `"title":"Ember Reel"`) || !strings.Contains(j, `"hash":"`+s.Hash+`"`) {
		t.Fatalf("SongJSON missing fields: %s", j)
	}
	if SongJSON(99) != "null" || !strings.HasPrefix(SongsJSON(0, 50), "[{") || SongsJSON(5, 50) != "[]" {
		t.Fatalf("JSON paging wrong")
	}
	if r := Render(""); !strings.Contains(r, "Ember Reel") {
		t.Fatalf("home render: %s", r)
	}
	if r := Render("song/1"); !strings.Contains(r, s.Hash) || !strings.Contains(r, "Progression") {
		t.Fatalf("song render: %s", r)
	}
	if r := Render("song/<script>"); strings.Contains(r, "<script>") {
		t.Fatalf("render echoes attacker path")
	}
}

// Every stored voice must be a chord tone, in range, uncrossed, and the
// three voices together must spell the whole triad -- for every tonic/mode.
func TestVoicingsAreLegalEverywhere(t *testing.T) {
	for tonic := 0; tonic < 12; tonic++ {
		for _, mode := range []string{"major", "minor"} {
			scale := scaleOffsets(mode)
			states := legalVoicings(tonic, scale)
			if len(states) == 0 || len(states) >= 64 {
				t.Fatalf("tonic %d %s: %d states, want 1-63 (gas bound)", tonic, mode, len(states))
			}
			seen := map[int]bool{}
			for _, v := range states {
				seen[v.degree] = true
				pcs := chordPCs(tonic, scale, v.degree)
				got := map[int]bool{v.bass % 12: true, v.tenor % 12: true, v.alto % 12: true}
				for _, pc := range pcs {
					if !got[pc] {
						t.Fatalf("tonic %d %s %+v misses chord tone %d", tonic, mode, v, pc)
					}
				}
				if !(v.bass < v.tenor && v.tenor < v.alto) {
					t.Fatalf("voice crossing %+v", v)
				}
				if v.bass < BassLow || v.bass > BassHigh || v.tenor < TenorLow || v.tenor > TenorHigh || v.alto < AltoLow || v.alto > AltoHigh {
					t.Fatalf("voice out of range %+v", v)
				}
			}
			if len(seen) != 7 {
				t.Fatalf("tonic %d %s: only %d degrees reachable", tonic, mode, len(seen))
			}
		}
	}
}

// The headline claim, checked the dumb way: enumerate every sequence of
// legal voicings for a 3-bar tune and confirm the DP found the minimum.
func TestDPEqualsBruteForce(t *testing.T) {
	melody := []int{69, 72, 76, 72, 74, 72, 71, 69, 65, 69, 72, 69}
	tonic, mode := 9, "minor"
	scale := scaleOffsets(mode)
	states := legalVoicings(tonic, scale)
	local := make([][]int, 3)
	for bar := 0; bar < 3; bar++ {
		local[bar] = make([]int, len(states))
		for s, v := range states {
			local[bar][s] = localCost(tonic, scale, melody, bar, 3, v)
		}
	}
	trans := make([][]int, len(states))
	for i := range states {
		trans[i] = make([]int, len(states))
		for j := range states {
			trans[i][j] = transitionCost(states[i], states[j])
		}
	}
	best := 1 << 30
	for a := range states {
		for b := range states {
			ab := local[0][a] + trans[a][b] + local[1][b]
			for c := range states {
				if total := ab + trans[b][c] + local[2][c]; total < best {
					best = total
				}
			}
		}
	}
	arr := harmonize(tonic, mode, melody)
	if arr.cost != best {
		t.Fatalf("DP cost %d != brute-force minimum %d", arr.cost, best)
	}
	if arr.cost > arr.naive {
		t.Fatalf("DP %d > naive %d", arr.cost, arr.naive)
	}
}

func TestDeterminismAndPreview(cur realm, t *testing.T) {
	songs = nil
	a := PreviewJSON(0, "major", 132, emberReel)
	b := PreviewJSON(0, "major", 132, emberReel)
	if a != b {
		t.Fatalf("preview not deterministic")
	}
	if Count() != 0 {
		t.Fatalf("preview stored state")
	}
	CreateSong(cross(cur), "Ember Reel", 0, "major", 132, emberReel)
	if !strings.Contains(a, `"hash":"`+songs[0].Hash+`"`) {
		t.Fatalf("preview hash != stored hash: %s vs %s", a, songs[0].Hash)
	}
	// A different tempo is a different score.
	if PreviewJSON(0, "major", 131, emberReel) == a {
		t.Fatalf("tempo not covered by hash")
	}
}

func TestForkLineageIsAcyclic(cur realm, t *testing.T) {
	songs = nil
	CreateSong(cross(cur), "Ember Reel", 0, "major", 132, emberReel)
	child := ForkSong(cross(cur), 1, "Ember Reel at Midnight", 0, "minor", 96,
		"72,75,79,75,77,75,74,72,74,79,74,70,72,0,75,0,79,80,79,75,77,75,74,72,74,70,74,79,75,72,0,0")
	grand := ForkSong(cross(cur), child, "Embers", 0, "minor", 96, "72,75,79,75,72,0,0,0")
	if songs[child-1].Depth != 1 || songs[grand-1].Depth != 2 {
		t.Fatalf("depths %d %d", songs[child-1].Depth, songs[grand-1].Depth)
	}
	for _, s := range songs {
		if s.ParentID >= s.ID {
			t.Fatalf("parent %d not before child %d: cycle possible", s.ParentID, s.ID)
		}
	}
	// Cross-realm panics cannot be recovered by the caller in Gno, so the
	// guard ForkSong runs first is exercised directly.
	mustPanic(t, "fork missing parent", func() { assertParent(99) })
	mustPanic(t, "fork self", func() { assertParent(Count() + 1) })
}

func TestInvalidInputsChangeNothing(cur realm, t *testing.T) {
	songs = nil
	CreateSong(cross(cur), "Good", 0, "major", 100, emberReel)
	cases := []struct {
		name   string
		title  string
		tonic  int
		mode   string
		tempo  int
		melody string
	}{
		{"empty title", "  ", 0, "major", 100, emberReel},
		{"markup title", "Hi <b>there</b>", 0, "major", 100, emberReel},
		{"quote title", `Say "hi"`, 0, "major", 100, emberReel},
		{"long title", strings.Repeat("a", 49), 0, "major", 100, emberReel},
		{"tonic", "X", 12, "major", 100, emberReel},
		{"mode", "X", 0, "dorian", 100, emberReel},
		{"tempo low", "X", 0, "major", 59, emberReel},
		{"tempo high", "X", 0, "major", 181, emberReel},
		{"too short", "X", 0, "major", 100, "72,76,79,76"},
		{"partial bar", "X", 0, "major", 100, "72,76,79,76,72"},
		{"too long", "X", 0, "major", 100, emberReel + ",72,76,79,76"},
		{"non-diatonic", "X", 0, "major", 100, "73,76,79,76,72,0,0,0"},
		{"too low", "X", 0, "major", 100, "59,76,79,76,72,0,0,0"},
		{"too high", "X", 0, "major", 100, "86,76,79,76,72,0,0,0"},
		{"not numbers", "X", 0, "major", 100, "72,x,79,76,72,0,0,0"},
		{"all rests", "X", 0, "major", 100, "0,0,0,0,0,0,0,0"},
	}
	for _, c := range cases {
		c := c
		// The exact validators create() runs, in order, before any state
		// write. (A panic across a realm boundary is unrecoverable in Gno,
		// so it cannot be asserted through CreateSong itself.)
		mustPanic(t, c.name, func() {
			validateTitle(c.title)
			validateMelody(c.tonic, c.mode, c.tempo, c.melody)
		})
		if Count() != 1 {
			t.Fatalf("%s changed state: count=%d", c.name, Count())
		}
	}
}

func TestParallelPerfectDetection(t *testing.T) {
	if !parallelPerfect(48, 55, 50, 57) { // C-G -> D-A, parallel fifths
		t.Fatalf("missed parallel fifths")
	}
	if !parallelPerfect(48, 60, 50, 62) { // parallel octaves
		t.Fatalf("missed parallel octaves")
	}
	if parallelPerfect(48, 55, 50, 55) { // one voice held: legal
		t.Fatalf("held voice flagged")
	}
	if parallelPerfect(48, 55, 43, 57) { // contrary motion into a fifth: legal here
		t.Fatalf("contrary motion flagged")
	}
}

func TestRestBarsAndMinimalSong(cur realm, t *testing.T) {
	songs = nil
	id := CreateSong(cross(cur), "One Note", 7, "major", 60, "79,0,0,0,0,0,0,0")
	if len(songs[id-1].Chords) != 2 {
		t.Fatalf("minimal song failed")
	}
}
