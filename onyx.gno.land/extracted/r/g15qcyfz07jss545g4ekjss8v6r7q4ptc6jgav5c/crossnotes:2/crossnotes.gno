// Package crossnotes keeps notes on posts and shows a note only when people who
// usually disagree both rate it helpful. It is seeded with real notes and ratings
// from X's public Community Notes data and scores them with X's open-source core
// rule (package bridging). New notes and ratings from gno.land accounts are scored
// the same way, in the transaction that adds them.
//
// The realm has no owner and no admin function: nobody can edit or remove a note,
// a rating or a status.
package crossnotes

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/bridging"
)

const (
	PlaceAfter     = 3   // ratings a new rater gives before their ratings count
	MaxRaterNotes  = 40  // ratings one account can give (bounds the gas of one Rate call)
	MaxNoteLen     = 280
	MaxURLLen      = 300
	Bins           = 8   // histogram bins over the rater axis
	AxisMin        = -1.2
	AxisMax        = 1.2
)

// Note is one note on one post, as read: the seeded data from X plus what gno.land
// raters changed. Seeded notes are kept in compact form (seedLines) and a state object
// is stored only once a gno.land rating touches the note, so the realm stays small.
type Note struct {
	ID        string
	PostURL   string
	Text      string
	Author    address // empty for notes seeded from X
	Seeded    bool
	XStatus   string        // X's official status for seeded notes
	Calibrate bool          // a settled note that new raters can start on
	Base      bridging.Sums // seeded ratings from X raters (fixed)
	Live      bridging.Sums // ratings from placed gno.land raters
	Helpful   [Bins]int     // raters who rated helpful or somewhat, by axis bin
	Unhelpful [Bins]int     // raters who rated not helpful, by axis bin
	Intercept float64
	Factor    float64
	Status    bridging.Status
	Height    int64 // block height of the last status change (or of creation)
}

// state is what gno.land ratings changed about one note. It is stored only once a
// placed gno.land rater touches the note; the agreement and lean are re-solved from
// the totals when read (that is a few float operations), so they are not stored.
type state struct {
	N                int // totals of the ratings from placed gno.land raters
	SX, SXX, SY, SXY float64
	Bins             string // 16 counts: helpful by axis bin, then not helpful by axis bin
	Status           bridging.Status
	Height           int64 // block of the last status change
}

func (st *state) live() bridging.Sums {
	return bridging.Sums{N: st.N, SX: st.SX, SXX: st.SXX, SY: st.SY, SXY: st.SXY}
}

func (st *state) setLive(s bridging.Sums) {
	st.N, st.SX, st.SXX, st.SY, st.SXY = s.N, s.SX, s.SXX, s.SY, s.SXY
}

// added is a note written on gno.land.
type added struct {
	PostURL string
	Text    string
	Author  address
	Height  int64
}

// Rater is a gno.land account that rates notes (as returned by GetRater).
type Rater struct {
	Addr      address
	Notes     []string // note IDs in rating order
	Values    []float64
	Intercept float64
	Factor    float64
	Placed    bool
}

// rater is how a Rater is stored: its ratings as two short strings.
type rater struct {
	Notes     string // comma-separated note IDs, in rating order
	Values    string // one character per rating: 1 helpful, h somewhat, 0 not helpful
	Intercept float64
	Factor    float64
	Placed    bool
}

func (r *rater) list() ([]string, []float64) {
	if r.Notes == "" {
		return nil, nil
	}
	ids := strings.Split(r.Notes, ",")
	vals := make([]float64, len(ids))
	for i := range ids {
		switch r.Values[i] {
		case '1':
			vals[i] = bridging.Helpful
		case 'h':
			vals[i] = bridging.SomewhatHelpful
		default:
			vals[i] = bridging.NotHelpful
		}
	}
	return ids, vals
}

func (r *rater) store(ids []string, vals []float64) {
	var b strings.Builder
	for _, v := range vals {
		switch v {
		case bridging.Helpful:
			b.WriteByte('1')
		case bridging.SomewhatHelpful:
			b.WriteByte('h')
		default:
			b.WriteByte('0')
		}
	}
	r.Notes, r.Values = strings.Join(ids, ","), b.String()
}

var (
	model      bridging.Model
	states     = map[string]*state{} // note id -> what gno.land changed; only notes rated here
	addedNotes = map[string]*added{}
	addedOrder []string
	raters     = map[string]*rater{} // address -> ratings
	nextID     = 1
	flips      int // status changes caused by gno.land ratings
	ratings    int // gno.land ratings received
	shownCount, notShownCount, needsMoreCount int // kept up to date so pages need not score every note
)

func init() {
	model = bridging.Model{Mu: seedMu, LambdaI: seedLambdaI, LambdaF: seedLambdaF, RaterLambdaI: seedRaterLambdaI, RaterLambdaF: seedRaterLambdaF,
		HelpfulMin: seedHelpfulMin, MaxFactor: seedMaxFactor, NotHelpfulMax: seedNotHelpfulMax}
	// precomputed by data/build_seed.py and checked by the tests
	shownCount, notShownCount, needsMoreCount = seedShown, seedNotShown, seedNeedsMore
}

func count(st bridging.Status, d int) {
	switch st {
	case bridging.CurrentlyHelpful:
		shownCount += d
	case bridging.CurrentlyNotHelpful:
		notShownCount += d
	default:
		needsMoreCount += d
	}
}

// allIDs lists every note: seeded ones in display order, then notes added here.
func allIDs() []string {
	ids := strings.Fields(seedOrder)
	return append(ids, addedOrder...)
}

func add(a, b bridging.Sums) bridging.Sums {
	return bridging.Sums{N: a.N + b.N, SX: a.SX + b.SX, SXX: a.SXX + b.SXX, SY: a.SY + b.SY, SXY: a.SXY + b.SXY}
}

func combined(n *Note) bridging.Sums { return add(n.Base, n.Live) }

// agreement is how a note's intercept is shown: Mu + intercept, the rating a rater of
// average generosity in the middle of the axis is expected to give (0 to 1).
func agreement(intercept float64) float64 { return model.Mu + intercept }

func bin(x float64) int {
	if x <= AxisMin {
		return 0
	}
	if x >= AxisMax {
		return Bins - 1
	}
	b := int((x - AxisMin) / (AxisMax - AxisMin) * Bins)
	if b >= Bins {
		b = Bins - 1
	}
	return b
}

const zeroBins = "0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0"

// moveBin adds d to one of the 16 counts in a Bins string.
func moveBin(s string, k, d int) string {
	parts := strings.Split(s, ",")
	parts[k] = strconv.Itoa(atoi(parts[k]) + d)
	return strings.Join(parts, ",")
}

// getNote assembles a note, or returns nil.
func getNote(id string) *Note {
	var n *Note
	if i := seedIndex(id); i >= 0 {
		n = parseSeed(seedLine(i))
		n.Base = seedSums(i)
	} else if a, ok := addedNotes[id]; ok {
		n = &Note{ID: id, PostURL: a.PostURL, Text: a.Text, Author: a.Author, Height: a.Height}
	} else {
		return nil
	}
	if st, ok := states[id]; ok {
		n.Live = st.live()
		for i, p := range strings.Split(st.Bins, ",") {
			if i < Bins {
				n.Helpful[i] += atoi(p)
			} else {
				n.Unhelpful[i-Bins] += atoi(p)
			}
		}
		n.Height = st.Height
	}
	n.Intercept, n.Factor, n.Status = model.Score(combined(n))
	return n
}

func mustNote(id string) *Note {
	n := getNote(id)
	if n == nil {
		panic("crossnotes: no note " + strconv.Quote(id))
	}
	return n
}

// mustState returns the stored state of a note, creating it on first use.
func mustState(id string) *state {
	if st, ok := states[id]; ok {
		return st
	}
	_, _, s := model.Score(baseOf(id))
	st := &state{Bins: zeroBins, Status: s}
	if a, ok := addedNotes[id]; ok {
		st.Height = a.Height
	}
	states[id] = st
	return st
}

// baseOf returns a note's seeded totals (zero for notes added here); it panics on unknown IDs.
func baseOf(id string) bridging.Sums {
	if i := seedIndex(id); i >= 0 {
		return seedSums(i)
	}
	if _, ok := addedNotes[id]; ok {
		return bridging.Sums{}
	}
	panic("crossnotes: no note " + strconv.Quote(id))
}

// ratingCount is a note's number of ratings (X's and gno.land's).
func ratingCount(id string) int {
	n := baseOf(id).N
	if st, ok := states[id]; ok {
		n += st.N
	}
	return n
}

// score returns a note's current agreement, lean and status without assembling it.
func score(id string) (float64, float64, bridging.Status) {
	s := baseOf(id)
	if st, ok := states[id]; ok {
		s = add(s, st.live())
	}
	return model.Score(s)
}

// rescore records the block of any status change and keeps the counters.
func rescore(id string, st *state) {
	_, _, s := score(id)
	if s != st.Status {
		count(st.Status, -1)
		count(s, 1)
		st.Status = s
		st.Height = runtime.ChainHeight()
	}
}

// ParseLevel maps "helpful", "somewhat", "not" to X's rating values.
func ParseLevel(level string) float64 {
	switch strings.ToLower(strings.TrimSpace(level)) {
	case "helpful", "yes", "1":
		return bridging.Helpful
	case "somewhat", "somewhat_helpful", "0.5":
		return bridging.SomewhatHelpful
	case "not", "not_helpful", "no", "0":
		return bridging.NotHelpful
	}
	panic("crossnotes: level must be helpful, somewhat or not")
}

// Rate records the caller's rating of a note ("helpful", "somewhat" or "not").
// A new account's first PlaceAfter ratings place it on the axis; from then on
// every rating it gives moves the notes it rated.
func Rate(cur realm, noteID, level string) string {
	caller := cur.Previous().Address()
	value := ParseLevel(level)
	_, _, status0 := score(noteID) // panics on unknown notes
	if a, ok := addedNotes[noteID]; ok && a.Author == caller {
		panic("crossnotes: authors cannot rate their own note")
	}
	r, ok := raters[caller.String()]
	if !ok {
		r = &rater{}
		raters[caller.String()] = r
	}
	ids, vals := r.list()

	// 1. take this rater's current contributions out of every note they rated,
	// so the rater is placed against notes they did not influence
	before := map[string]bridging.Status{noteID: status0}
	if r.Placed {
		for i, id := range ids {
			st := mustState(id)
			before[id] = st.Status
			unapply(st, r, vals[i])
		}
	}

	// 2. record the rating
	found := false
	for i, id := range ids {
		if id == noteID {
			vals[i] = value
			found = true
		}
	}
	if !found {
		if len(ids) >= MaxRaterNotes {
			panic("crossnotes: this account has rated the maximum number of notes")
		}
		ids = append(ids, noteID)
		vals = append(vals, value)
		ratings++
	}

	// 3. place the rater: fit their intercept and factor from the notes they rated
	var s bridging.Sums
	for i, id := range ids {
		in, f, _ := score(id)
		s.Add(f, vals[i]-model.Mu-in)
	}
	r.Intercept, r.Factor = model.SolveRater(s)
	r.Placed = len(ids) >= PlaceAfter

	// 4. put the contributions back with the new position and re-score
	if r.Placed {
		for i, id := range ids {
			st := mustState(id)
			if _, ok := before[id]; !ok {
				before[id] = st.Status
			}
			apply(st, r, vals[i])
			rescore(id, st)
			if st.Status != before[id] {
				flips++
			}
		}
	}
	r.store(ids, vals)
	in, f, st := score(noteID)
	chain.Emit("Rated", "note", noteID, "level", level, "status", st.String(),
		"agreement", bridging.Fmt(agreement(in)), "lean", bridging.Fmt(f))
	if !r.Placed {
		return ufmt.Sprintf("saved; rate %d more to be placed", PlaceAfter-len(ids))
	}
	return st.String()
}

func apply(st *state, r *rater, v float64) {
	s := st.live()
	s.Add(r.Factor, v-model.Mu-r.Intercept)
	st.setLive(s)
	if v >= bridging.SomewhatHelpful {
		st.Bins = moveBin(st.Bins, bin(r.Factor), 1)
	} else {
		st.Bins = moveBin(st.Bins, Bins+bin(r.Factor), 1)
	}
}

func unapply(st *state, r *rater, v float64) {
	s := st.live()
	s.Remove(r.Factor, v-model.Mu-r.Intercept)
	st.setLive(s)
	if v >= bridging.SomewhatHelpful {
		st.Bins = moveBin(st.Bins, bin(r.Factor), -1)
	} else {
		st.Bins = moveBin(st.Bins, Bins+bin(r.Factor), -1)
	}
}

// AddNote adds a note to any post or page (an https URL). Returns the note ID.
func AddNote(cur realm, postURL, text string) string {
	caller := cur.Previous().Address()
	postURL = strings.TrimSpace(postURL)
	text = strings.TrimSpace(text)
	if !strings.HasPrefix(postURL, "https://") || len(postURL) > MaxURLLen || strings.ContainsAny(postURL, " \t\n()[]<>\"") {
		panic("crossnotes: post must be an https URL without spaces or brackets")
	}
	if len(text) == 0 || len(text) > MaxNoteLen {
		panic(ufmt.Sprintf("crossnotes: note must be 1-%d characters", MaxNoteLen))
	}
	id := "c" + strconv.Itoa(nextID)
	nextID++
	addedNotes[id] = &added{PostURL: postURL, Text: text, Author: caller, Height: runtime.ChainHeight()}
	addedOrder = append(addedOrder, id)
	needsMoreCount++
	chain.Emit("NoteAdded", "note", id, "post", postURL)
	return id
}

// GetNote returns a note.
func GetNote(id string) Note {
	return *mustNote(id)
}

// GetRater returns a rater (zero value if unknown).
func GetRater(addr address) Rater {
	out := Rater{Addr: addr}
	if r, ok := raters[addr.String()]; ok {
		out.Notes, out.Values = r.list()
		out.Intercept, out.Factor, out.Placed = r.Intercept, r.Factor, r.Placed
	}
	return out
}

// RatingOf returns the rating an account gave a note, or -1.
func RatingOf(id string, addr address) float64 {
	r := GetRater(addr)
	for i, n := range r.Notes {
		if n == id {
			return r.Values[i]
		}
	}
	return -1
}
