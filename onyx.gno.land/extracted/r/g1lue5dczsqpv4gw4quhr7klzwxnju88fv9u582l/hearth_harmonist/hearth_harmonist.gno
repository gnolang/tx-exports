// Package hearth_harmonist turns a submitted melody into a complete,
// three-voice tavern arrangement, computed entirely inside the realm.
//
// A song is 2-8 bars of 4/4 (one melody step per quarter note, 0 = rest).
// For every bar the realm enumerates every legal voicing of every diatonic
// triad (bass, tenor and alto in fixed ranges, no voice crossing, all three
// chord tones present) and then runs exact dynamic programming (Viterbi)
// over the bars. The objective is published, integer-only and deterministic:
// melody/chord fit, cadence, inversions, spacing, voice movement, leaps and
// parallel fifths/octaves all carry fixed penalties (see localCost and
// transitionCost). The stored accompaniment is therefore not a suggestion
// from a server: it is the provably cheapest legal arrangement under those
// rules, and anyone can re-derive it from the melody alone.
//
// The realm also stores the cost of a naive baseline (cheapest bar chosen
// independently, ignoring its neighbours) under the same objective, a
// SHA-256 hash of the canonical score, and fork lineage. Parent IDs are
// always smaller than child IDs, so lineage is acyclic by construction.
package hearth_harmonist

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// Published bounds. They keep every transaction's work small and fixed:
// at most 8 bars, and (for any tonic/mode) well under 64 legal voicings
// per bar, so the DP examines at most ~7*64*64 transitions.
const (
	StepsPerBar = 4
	MinBars     = 2
	MaxBars     = 8
	MinTempo    = 60
	MaxTempo    = 180
	MaxTitleLen = 48
	MelodyLow   = 60 // middle C
	MelodyHigh  = 84 // C6
	BassLow     = 38
	BassHigh    = 50
	TenorLow    = 50
	TenorHigh   = 60
	AltoLow     = 57
	AltoHigh    = 67
	MaxPage     = 50
)

// Song is one stored arrangement. Chords holds one scale degree (0-6) per
// bar; Bass/Tenor/Alto hold one MIDI note per bar.
type Song struct {
	ID        int
	Title     string
	Composer  string
	Tonic     int // pitch class, 0 = C
	Mode      string
	Tempo     int
	Melody    []int
	Chords    []int
	Bass      []int
	Tenor     []int
	Alto      []int
	Cost      int // optimal DP cost
	NaiveCost int // independent-bar baseline, same objective
	Hash      string
	ParentID  int // 0 = original
	Depth     int
	Height    int64
}

var songs []Song

// voicing is one DP state: a diatonic triad in a concrete register.
type voicing struct {
	degree int
	bass   int
	tenor  int
	alto   int
}

// arrangement is the pure result of harmonizing a melody.
type arrangement struct {
	chords []int
	bass   []int
	tenor  []int
	alto   []int
	cost   int
	naive  int
}

// ---------- public crossing functions ----------

// CreateSong validates a melody, harmonizes it optimally on-chain, stores
// the score and returns the new song ID (IDs start at 1).
// melody is comma-separated MIDI notes, 0 for a rest, 8-32 steps in
// multiples of 4; every sounded note must be diatonic to tonic/mode.
func CreateSong(cur realm, title string, tonic int, mode string, tempo int, melody string) int {
	return create(cur, 0, title, tonic, mode, tempo, melody)
}

// ForkSong stores a new arrangement as a descendant of an existing song.
// The melody may be changed freely; lineage, not similarity, is recorded.
func ForkSong(cur realm, parentID int, title string, tonic int, mode string, tempo int, melody string) int {
	assertParent(parentID)
	return create(cur, parentID, title, tonic, mode, tempo, melody)
}

func create(cur realm, parentID int, title string, tonic int, mode string, tempo int, melodyCSV string) int {
	// Validate and compute everything before touching state, so a rejected
	// song can never leave a partial write behind.
	title = validateTitle(title)
	melody := validateMelody(tonic, mode, tempo, melodyCSV)
	arr := harmonize(tonic, mode, melody)

	depth := 0
	if parentID > 0 {
		depth = songs[parentID-1].Depth + 1
	}
	s := Song{
		ID:        len(songs) + 1,
		Title:     title,
		Composer:  string(cur.Previous().Address()),
		Tonic:     tonic,
		Mode:      mode,
		Tempo:     tempo,
		Melody:    melody,
		Chords:    arr.chords,
		Bass:      arr.bass,
		Tenor:     arr.tenor,
		Alto:      arr.alto,
		Cost:      arr.cost,
		NaiveCost: arr.naive,
		Hash:      scoreHash(tonic, mode, tempo, melody, arr),
		ParentID:  parentID,
		Depth:     depth,
		Height:    runtime.ChainHeight(),
	}
	songs = append(songs, s)
	chain.Emit("SongCreated",
		"id", strconv.Itoa(s.ID),
		"parent", strconv.Itoa(parentID),
		"cost", strconv.Itoa(s.Cost),
		"hash", s.Hash,
	)
	return s.ID
}

// ---------- public read functions ----------

// Count returns how many songs are stored.
func Count() int { return len(songs) }

// SongJSON returns one song as JSON, or "null" if it does not exist.
func SongJSON(id int) string {
	if id < 1 || id > len(songs) {
		return "null"
	}
	return songJSON(songs[id-1])
}

// SongsJSON returns a bounded page of songs, oldest first, as a JSON array.
func SongsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 || limit > MaxPage {
		limit = MaxPage
	}
	var b strings.Builder
	b.WriteString("[")
	n := 0
	for i := offset; i < len(songs) && n < limit; i++ {
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString(songJSON(songs[i]))
		n++
	}
	b.WriteString("]")
	return b.String()
}

// PreviewJSON runs the exact same harmonizer as CreateSong without storing
// anything, so a client can audition the arrangement a transaction would
// produce before signing it. It panics on invalid input, like CreateSong.
func PreviewJSON(tonic int, mode string, tempo int, melodyCSV string) string {
	melody := validateMelody(tonic, mode, tempo, melodyCSV)
	arr := harmonize(tonic, mode, melody)
	return "{" +
		`"tonic":` + strconv.Itoa(tonic) +
		`,"mode":` + jsonString(mode) +
		`,"tempo":` + strconv.Itoa(tempo) +
		`,"melody":` + jsonInts(melody) +
		`,"chords":` + jsonInts(arr.chords) +
		`,"bass":` + jsonInts(arr.bass) +
		`,"tenor":` + jsonInts(arr.tenor) +
		`,"alto":` + jsonInts(arr.alto) +
		`,"cost":` + strconv.Itoa(arr.cost) +
		`,"naiveCost":` + strconv.Itoa(arr.naive) +
		`,"hash":` + jsonString(scoreHash(tonic, mode, tempo, melody, arr)) +
		"}"
}

// ---------- validation ----------

func assertParent(parentID int) {
	if parentID < 1 || parentID > len(songs) {
		panic("parent song does not exist")
	}
}

func validateTitle(title string) string {
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic("title must be 1-48 characters")
	}
	// A deliberately small charset: titles are rendered into markdown and
	// JSON, so markup, quotes and control characters are refused at the door
	// rather than escaped differently in every client.
	for i := 0; i < len(title); i++ {
		c := title[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '-' || c == '\'' || c == '.' || c == ',' || c == '!' || c == '?'
		if !ok {
			panic("title may only contain letters, digits, spaces and - ' . , ! ?")
		}
	}
	return title
}

func scaleOffsets(mode string) []int {
	switch mode {
	case "major":
		return []int{0, 2, 4, 5, 7, 9, 11}
	case "minor": // natural minor
		return []int{0, 2, 3, 5, 7, 8, 10}
	}
	panic("mode must be major or minor")
}

func validateMelody(tonic int, mode string, tempo int, csv string) []int {
	if tonic < 0 || tonic > 11 {
		panic("tonic must be a pitch class 0-11")
	}
	scale := scaleOffsets(mode)
	if tempo < MinTempo || tempo > MaxTempo {
		panic("tempo must be 60-180")
	}
	parts := strings.Split(csv, ",")
	if len(parts)%StepsPerBar != 0 || len(parts) < MinBars*StepsPerBar || len(parts) > MaxBars*StepsPerBar {
		panic("melody must be 8-32 steps, in whole bars of 4")
	}
	melody := make([]int, len(parts))
	sounded := 0
	for i, p := range parts {
		n, err := strconv.Atoi(strings.TrimSpace(p))
		if err != nil {
			panic("melody must be comma-separated integers")
		}
		if n == 0 {
			continue // rest
		}
		if n < MelodyLow || n > MelodyHigh {
			panic("melody notes must be MIDI 60-84, or 0 for a rest")
		}
		if !inScale(scale, (n-tonic+120)%12) {
			panic("melody note is not diatonic to the chosen key")
		}
		melody[i] = n
		sounded++
	}
	if sounded == 0 {
		panic("melody must contain at least one note")
	}
	return melody
}

func inScale(scale []int, pc int) bool {
	for _, s := range scale {
		if s == pc {
			return true
		}
	}
	return false
}

// ---------- the harmonizer ----------

// chordPCs returns the pitch classes of the diatonic triad on a degree.
func chordPCs(tonic int, scale []int, degree int) []int {
	pcs := make([]int, 3)
	for i := 0; i < 3; i++ {
		pcs[i] = (tonic + scale[(degree+2*i)%7]) % 12
	}
	return pcs
}

func notesFor(pc, lo, hi int) []int {
	var out []int
	for n := lo; n <= hi; n++ {
		if n%12 == pc {
			out = append(out, n)
		}
	}
	return out
}

// legalVoicings enumerates, in a fixed order, every voicing of every
// diatonic triad with all three chord tones present, each voice inside its
// range and bass < tenor < alto. Fixed order is what makes DP tie-breaking
// (strict improvement only) deterministic across nodes and time.
func legalVoicings(tonic int, scale []int) []voicing {
	var out []voicing
	for degree := 0; degree < 7; degree++ {
		pcs := chordPCs(tonic, scale, degree)
		for bi := 0; bi < 3; bi++ {
			for ti := 0; ti < 3; ti++ {
				if ti == bi {
					continue
				}
				ai := 3 - bi - ti // the remaining chord tone
				for _, b := range notesFor(pcs[bi], BassLow, BassHigh) {
					for _, t := range notesFor(pcs[ti], TenorLow, TenorHigh) {
						if t <= b {
							continue
						}
						for _, a := range notesFor(pcs[ai], AltoLow, AltoHigh) {
							if a <= t {
								continue
							}
							out = append(out, voicing{degree, b, t, a})
						}
					}
				}
			}
		}
	}
	return out
}

// localCost prices one voicing in one bar, ignoring its neighbours.
func localCost(tonic int, scale []int, melody []int, bar, bars int, v voicing) int {
	cost := 0
	pcs := chordPCs(tonic, scale, v.degree)

	// Melody fit: a chord tone is free; another diatonic note is a passing
	// tone, priced by metric weight (downbeat dearest).
	weights := []int{48, 20, 32, 20}
	lowest := 0
	for step := 0; step < StepsPerBar; step++ {
		n := melody[bar*StepsPerBar+step]
		if n == 0 {
			continue
		}
		if lowest == 0 || n < lowest {
			lowest = n
		}
		pc := n % 12
		if pc != pcs[0] && pc != pcs[1] && pc != pcs[2] {
			cost += weights[step]
		}
	}
	// Keep the alto under the tune.
	if lowest > 0 && v.alto >= lowest {
		cost += 10 + (v.alto-lowest)*4
	}
	// Diminished triads (vii in major, ii in minor) are legal but unstable.
	if (pcs[2]-pcs[0]+12)%12 == 6 {
		cost += 25
	}
	// Inversions: third in the bass is gentle, fifth in the bass less so.
	if v.bass%12 == pcs[1] {
		cost += 6
	} else if v.bass%12 == pcs[2] {
		cost += 10
	}
	// Wide-open spacing between neighbouring voices.
	if g := v.tenor - v.bass; g > 12 {
		cost += (g - 12) * 2
	}
	if g := v.alto - v.tenor; g > 12 {
		cost += (g - 12) * 2
	}
	// Cadence pressure: begin near home, end at home unless the melody
	// really refuses to.
	if bar == 0 && v.degree != 0 {
		cost += 12
	}
	if bar == bars-1 && v.degree != 0 {
		cost += 34
	}
	return cost
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

// parallelPerfect reports parallel fifths or octaves between one pair of
// voices: a perfect interval, both voices moving, in the same direction,
// into the same kind of perfect interval.
func parallelPerfect(a1, b1, a2, b2 int) bool {
	i1 := (b1 - a1) % 12
	i2 := (b2 - a2) % 12
	if i1 != i2 || (i1 != 0 && i1 != 7) {
		return false
	}
	da, db := a2-a1, b2-b1
	return da != 0 && db != 0 && (da > 0) == (db > 0)
}

// transitionCost prices moving from one bar's voicing to the next.
func moveCost(m, limit int) int {
	cost := abs(m) * 2 // every semitone a singer must travel
	if abs(m) > limit {
		cost += (abs(m) - limit) * 5 // leaps are dearer than steps
	}
	return cost
}

func transitionCost(p, v voicing) int {
	// Basses may stride a little further than the upper voices.
	cost := moveCost(v.bass-p.bass, 7) + moveCost(v.tenor-p.tenor, 5) + moveCost(v.alto-p.alto, 5)
	if parallelPerfect(p.bass, p.tenor, v.bass, v.tenor) {
		cost += 42
	}
	if parallelPerfect(p.bass, p.alto, v.bass, v.alto) {
		cost += 42
	}
	if parallelPerfect(p.tenor, p.alto, v.tenor, v.alto) {
		cost += 42
	}
	// The classic retrogression: dominant falling back to subdominant.
	if p.degree == 4 && v.degree == 3 {
		cost += 16
	}
	// A completely frozen bar is allowed, just slightly dull.
	if p == v {
		cost += 10
	} else if p.degree == v.degree {
		cost += 5 // harmonic rhythm: a new bar usually wants a new chord
	}
	return cost
}

// harmonize is exact Viterbi dynamic programming over bars x voicings.
// dp[s] is the cheapest cost of all bars so far ending in state s; because
// every legal state and transition is examined, the result is the global
// optimum of the published objective, not a greedy approximation.
func harmonize(tonic int, mode string, melody []int) arrangement {
	scale := scaleOffsets(mode)
	states := legalVoicings(tonic, scale)
	bars := len(melody) / StepsPerBar

	local := make([][]int, bars)
	for bar := 0; bar < bars; bar++ {
		local[bar] = make([]int, len(states))
		for s, v := range states {
			local[bar][s] = localCost(tonic, scale, melody, bar, bars, v)
		}
	}

	// Transition costs do not depend on the bar, so price each ordered pair
	// of voicings once instead of once per bar. On an interpreter that
	// charges gas per operation this is the difference between a song and
	// a block: at most 46x46 pricings, then the DP itself is table lookups.
	n := len(states)
	trans := make([]int, n*n)
	for i := range states {
		for j := range states {
			trans[i*n+j] = transitionCost(states[i], states[j])
		}
	}

	const inf = 1 << 30
	dp := make([]int, len(states))
	copy(dp, local[0])
	// back[bar][s] = best previous state for state s in bar (bar >= 1).
	back := make([][]int, bars)
	for bar := 1; bar < bars; bar++ {
		next := make([]int, len(states))
		back[bar] = make([]int, len(states))
		for s := range states {
			best, bestPrev := inf, 0
			for p := range states {
				c := dp[p] + trans[p*n+s]
				if c < best { // strict: earliest state wins ties
					best, bestPrev = c, p
				}
			}
			next[s] = best + local[bar][s]
			back[bar][s] = bestPrev
		}
		dp = next
	}

	end := 0
	for s := range states {
		if dp[s] < dp[end] {
			end = s
		}
	}
	chosen := make([]int, bars)
	chosen[bars-1] = end
	for bar := bars - 1; bar > 0; bar-- {
		chosen[bar-1] = back[bar][chosen[bar]]
	}

	// Naive baseline: cheapest bar in isolation, then pay the transitions
	// it never looked at. Same objective, so Cost <= NaiveCost always.
	naive := 0
	prev := -1
	for bar := 0; bar < bars; bar++ {
		best := 0
		for s := range states {
			if local[bar][s] < local[bar][best] {
				best = s
			}
		}
		naive += local[bar][best]
		if prev >= 0 {
			naive += trans[prev*n+best]
		}
		prev = best
	}

	arr := arrangement{cost: dp[end], naive: naive}
	for bar := 0; bar < bars; bar++ {
		v := states[chosen[bar]]
		arr.chords = append(arr.chords, v.degree)
		arr.bass = append(arr.bass, v.bass)
		arr.tenor = append(arr.tenor, v.tenor)
		arr.alto = append(arr.alto, v.alto)
	}
	return arr
}

// scoreHash hashes the canonical score, so a client can verify that the
// notes it plays are exactly the notes the realm computed.
func scoreHash(tonic int, mode string, tempo int, melody []int, a arrangement) string {
	canonical := "hearth-harmonist/v1|" + strconv.Itoa(tonic) + "|" + mode + "|" +
		strconv.Itoa(tempo) + "|" + joinInts(melody) + "|" + joinInts(a.chords) + "|" +
		joinInts(a.bass) + "|" + joinInts(a.tenor) + "|" + joinInts(a.alto)
	sum := sha256.Sum256([]byte(canonical))
	return hex.EncodeToString(sum[:])
}

// ---------- encoding helpers ----------

func joinInts(ns []int) string {
	parts := make([]string, len(ns))
	for i, n := range ns {
		parts[i] = strconv.Itoa(n)
	}
	return strings.Join(parts, ",")
}

func jsonInts(ns []int) string { return "[" + joinInts(ns) + "]" }

// jsonString escapes the small set of strings this realm emits. Titles are
// already restricted at input; this is defence in depth, not the only line.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteString("\"")
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteString("\\")
			b.WriteString(string(c))
		case c < 0x20:
			b.WriteString("\\u00")
			b.WriteString(hex.EncodeToString([]byte{c}))
		default:
			b.WriteString(string(c))
		}
	}
	b.WriteString("\"")
	return b.String()
}

func songJSON(s Song) string {
	return "{" +
		`"id":` + strconv.Itoa(s.ID) +
		`,"title":` + jsonString(s.Title) +
		`,"composer":` + jsonString(s.Composer) +
		`,"tonic":` + strconv.Itoa(s.Tonic) +
		`,"mode":` + jsonString(s.Mode) +
		`,"tempo":` + strconv.Itoa(s.Tempo) +
		`,"melody":` + jsonInts(s.Melody) +
		`,"chords":` + jsonInts(s.Chords) +
		`,"bass":` + jsonInts(s.Bass) +
		`,"tenor":` + jsonInts(s.Tenor) +
		`,"alto":` + jsonInts(s.Alto) +
		`,"cost":` + strconv.Itoa(s.Cost) +
		`,"naiveCost":` + strconv.Itoa(s.NaiveCost) +
		`,"hash":` + jsonString(s.Hash) +
		`,"parentId":` + strconv.Itoa(s.ParentID) +
		`,"depth":` + strconv.Itoa(s.Depth) +
		`,"height":` + strconv.FormatInt(s.Height, 10) +
		"}"
}

// ---------- Render ----------

var romanMajor = []string{"I", "ii", "iii", "IV", "V", "vi", "vii°"}
var romanMinor = []string{"i", "ii°", "III", "iv", "v", "VI", "VII"}
var noteNames = []string{"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"}

func chordName(s Song, degree int) string {
	if s.Mode == "minor" {
		return romanMinor[degree]
	}
	return romanMajor[degree]
}

func progression(s Song) string {
	parts := make([]string, len(s.Chords))
	for i, d := range s.Chords {
		parts[i] = chordName(s, d)
	}
	return strings.Join(parts, " – ")
}

// Render serves "" (the songbook) and "song/<id>". Titles were restricted
// to a markup-free charset on the way in, and no path segment is ever
// echoed back, so attacker-controlled input cannot inject markdown.
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# Hearth Harmonist\n\n")
		b.WriteString("Bring a melody; the realm writes the accompaniment. " +
			"Every arrangement below is the provably cheapest legal three-voice " +
			"harmonization under the realm's published voice-leading rules, " +
			"computed on-chain by dynamic programming.\n\n")
		b.WriteString("Songs in the book: **" + strconv.Itoa(len(songs)) + "**\n\n")
		if len(songs) == 0 {
			b.WriteString("_The hearth is lit, but nobody has sung yet._\n")
		}
		start := 0
		if len(songs) > 20 {
			start = len(songs) - 20
		}
		for i := len(songs) - 1; i >= start; i-- {
			s := songs[i]
			b.WriteString("- **#" + strconv.Itoa(s.ID) + " " + s.Title + "** — " +
				noteNames[s.Tonic] + " " + s.Mode + ", " + strconv.Itoa(s.Tempo) + " bpm, " +
				progression(s) + " (cost " + strconv.Itoa(s.Cost) + " vs naive " +
				strconv.Itoa(s.NaiveCost) + ") · `song/" + strconv.Itoa(s.ID) + "`\n")
		}
		b.WriteString("\nCall `CreateSong(title, tonic, mode, tempo, melody)` with " +
			"8-32 comma-separated MIDI notes (0 = rest), or `PreviewJSON` to hear " +
			"the arrangement before you sign.\n")
		return b.String()
	}
	if strings.HasPrefix(path, "song/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "song/"))
		if err == nil && id >= 1 && id <= len(songs) {
			s := songs[id-1]
			var b strings.Builder
			b.WriteString("# #" + strconv.Itoa(s.ID) + " " + s.Title + "\n\n")
			b.WriteString("- Key: " + noteNames[s.Tonic] + " " + s.Mode + " · " + strconv.Itoa(s.Tempo) + " bpm\n")
			b.WriteString("- Progression: " + progression(s) + "\n")
			b.WriteString("- Optimal cost: **" + strconv.Itoa(s.Cost) + "** · naive baseline: " + strconv.Itoa(s.NaiveCost) + "\n")
			b.WriteString("- Composer: `" + s.Composer + "` · block " + strconv.FormatInt(s.Height, 10) + "\n")
			if s.ParentID > 0 {
				b.WriteString("- Forked from: `song/" + strconv.Itoa(s.ParentID) + "` (depth " + strconv.Itoa(s.Depth) + ")\n")
			}
			b.WriteString("- Score SHA-256: `" + s.Hash + "`\n\n")
			b.WriteString("| voice | notes |\n|---|---|\n")
			b.WriteString("| melody | " + joinInts(s.Melody) + " |\n")
			b.WriteString("| alto | " + joinInts(s.Alto) + " |\n")
			b.WriteString("| tenor | " + joinInts(s.Tenor) + " |\n")
			b.WriteString("| bass | " + joinInts(s.Bass) + " |\n")
			return b.String()
		}
	}
	return "# Hearth Harmonist\n\nNo such page. Try the songbook, or `song/<id>`.\n"
}
