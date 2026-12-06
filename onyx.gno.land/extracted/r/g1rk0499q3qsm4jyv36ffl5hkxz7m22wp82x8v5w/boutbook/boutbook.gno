// BoutBook — a fight card whose ratings are recomputed from countersigned bouts,
// never stored.
//
// The hard part of an online ladder is not the arithmetic, it is deciding what
// counts as a result. Here a result needs two signatures: one fighter declares
// the bout with a score, the rival countersigns it, and only then does it become
// a bout. A one-sided claim is visible (PendingBids) but moves nothing, which
// means nobody can farm rating by declaring wins against an absent opponent.
//
// Nothing else about the rating is remembered. There is no stored rating field,
// no cached standings: every read replays the confirmed bouts, in confirmation
// order, through integer-only Elo arithmetic. Three consequences the tests pin:
//
//   - the two ratings a bout touches move by exactly the same amount, so the
//     ladder's rating pool is conserved;
//   - a rating can never fall below the floor, and when the floor binds the
//     realm reports the exact number of points that were *not* transferred
//     (FloorShortfall) instead of quietly losing them;
//   - the winner is whoever the score says, not whoever filed the claim.
package boutbook

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Bout is one confirmed result: both fighters signed it, so it counts.
type Bout struct {
	ID        int
	Winner    string
	Loser     string
	WinnerPts int
	LoserPts  int
	Note      string
	Declared  int64 // block height of the declaration
	Confirmed int64 // block height of the countersignature
}

// Bid is a one-sided claim: the challenger says "I beat this rival by this
// score". It only becomes a Bout when the rival confirms it.
type Bid struct {
	ID         int
	Challenger string
	Rival      string
	ChallPts   int
	RivalPts   int
	Note       string
	Height     int64
}

// Ladder is one fight card. Fighters is kept sorted by address; Bout order is
// the order in which bouts were confirmed, which is the replay order.
type Ladder struct {
	Slug     string
	Title    string
	Boss     string // opened the ladder; the card's public name is tied to them
	Fighters []string
	Bouts    []*Bout
	Bids     []*Bid
	nextBout int
	nextBid  int
}

// Standing is one fighter's derived record. Rating is not stored anywhere: it
// is what replaying the confirmed bouts produces.
type Standing struct {
	Addr   string
	Rating int
	Wins   int
	Losses int
	Bouts  int
}

var (
	ladders  []*Ladder
	ladderBy = map[string]*Ladder{}
)

const (
	seedRating = 1200 // every fighter starts here
	floorRating = 100 // a rating can never go below this
	eloK       = 32  // points a perfectly expected result would move

	maxSlugLen  = 32
	maxTitleLen = 120
	maxNoteLen  = 140
	maxLadders  = 40
	maxFighters = 64
	maxBouts    = 600
	maxBids     = 200
	maxPoints   = 999

	renderBouts = 12
)

// eloSteps[k] is how far the expectation moves away from 500 permille for a
// rating gap of k×50 points (k = 0..8). The expectation is built as 500 ±
// eloSteps[k], so the two fighters in any pairing are exact mirrors of each
// other by construction rather than by coincidence of a hand-written table —
// that is what makes the pair's rating change exactly equal and opposite.
var eloSteps = [9]int{0, 60, 120, 190, 250, 310, 360, 400, 430}

// expectedPm is the winner's expected score in permille. gap is
// loserRating − winnerRating, so a positive gap means the winner was the
// underdog and the winner was expected to score below 500.
//
// The gap is clamped to ±400 and rounded to the nearest 50-point bucket, so an
// integer step function decides every number and every node replays the same
// result. expectedPm(g) + expectedPm(−g) == 1000 for every g, which is the
// property the conservation test leans on.
func expectedPm(gap int) int {
	d := -gap // d = winnerRating − loserRating
	if d < -400 {
		d = -400
	}
	if d > 400 {
		d = 400
	}
	a := d
	if a < 0 {
		a = -a
	}
	k := (a + 25) / 50 // nearest bucket; ties round away from 500
	if k > 8 {
		k = 8
	}
	if d >= 0 {
		return 500 + eloSteps[k] // the stronger fighter was expected to win
	}
	return 500 - eloSteps[k]
}

// EloDelta is how many points the winner takes from the loser. Integer math
// only, and positive for every possible pair of ratings: the winner always gains
// at least 2 points, because the expectation never exceeds 930 permille.
func EloDelta(winnerRating, loserRating int) int {
	return eloK * (1000 - expectedPm(loserRating-winnerRating)) / 1000
}

// OpenLadder creates an empty ladder whose boss is the caller. The boss is not
// enrolled automatically: a fighter is someone who signed up as one.
func OpenLadder(cur realm, slug, title string) {
	newLadder(cur.Previous().Address().String(), slug, title)
}

// newLadder is the caller-free core of OpenLadder.
func newLadder(boss, slug, title string) *Ladder {
	if msg := checkSlug(slug); msg != "" {
		panic(msg)
	}
	t := strings.TrimSpace(title)
	if t == "" || len(t) > maxTitleLen {
		panic("boutbook: title must be 1..120 bytes")
	}
	if _, ok := ladderBy[slug]; ok {
		panic("boutbook: ladder already exists: " + slug)
	}
	if len(ladders) >= maxLadders {
		panic("boutbook: ladder cap reached")
	}
	g := &Ladder{Slug: slug, Title: t, Boss: boss, nextBout: 1, nextBid: 1}
	ladders = append(ladders, g)
	ladderBy[slug] = g
	return g
}

// Enlist enrolls the caller as a fighter at the seed rating. Self-service on
// purpose: a ladder nobody can join is not a ladder.
func Enlist(cur realm, slug string) {
	enlist(mustLadder(slug), cur.Previous().Address().String())
}

func enlist(g *Ladder, caller string) {
	if fighterIndex(g, caller) >= 0 {
		panic("boutbook: already enlisted: " + caller)
	}
	if len(g.Fighters) >= maxFighters {
		panic("boutbook: fighter cap reached")
	}
	g.Fighters = insertSorted(g.Fighters, caller)
}

// Propose declares a bout against rival. The caller states both scores; the
// bout does not count until the rival confirms it. Scores must differ — a bout
// with equal scores has no winner, and this realm asks for the tiebreak instead
// of silently recording a draw nobody agreed on.
func Propose(cur realm, slug, rival string, myScore, theirScore int, note string) int {
	return propose(mustLadder(slug), cur.Previous().Address().String(), rival, myScore, theirScore, note)
}

func propose(g *Ladder, challenger, rival string, myScore, theirScore int, note string) int {
	if fighterIndex(g, challenger) < 0 {
		panic("boutbook: caller is not enlisted in " + g.Slug)
	}
	a := address(strings.TrimSpace(rival))
	if !a.IsValid() {
		panic("boutbook: rival must be a valid g1 address")
	}
	r := a.String()
	if r == challenger {
		panic("boutbook: a fighter cannot fight themselves")
	}
	if fighterIndex(g, r) < 0 {
		panic("boutbook: rival is not enlisted in " + g.Slug)
	}
	if myScore < 0 || myScore > maxPoints || theirScore < 0 || theirScore > maxPoints {
		panic("boutbook: scores must be 0..999")
	}
	if myScore == theirScore {
		panic("boutbook: scores must differ — a bout has a winner")
	}
	n := strings.TrimSpace(note)
	if len(n) > maxNoteLen {
		panic("boutbook: note must be at most 140 bytes")
	}
	if bidIndex(g, challenger, r) >= 0 || bidIndex(g, r, challenger) >= 0 {
		panic("boutbook: a bid between these two is already pending")
	}
	if len(g.Bids) >= maxBids {
		panic("boutbook: pending bid cap reached")
	}
	id := g.nextBid
	g.nextBid++
	g.Bids = append(g.Bids, &Bid{ID: id, Challenger: challenger, Rival: r,
		ChallPts: myScore, RivalPts: theirScore, Note: n, Height: runtime.ChainHeight()})
	return id
}

// Confirm countersigns the pending bid that challenger filed against the
// caller. Only the named rival can do it; that is the whole point — a bout
// exists only when both sides have signed it.
func Confirm(cur realm, slug, challenger string) int {
	return confirm(mustLadder(slug), cur.Previous().Address().String(), challenger, runtime.ChainHeight())
}

func confirm(g *Ladder, caller, challenger string, height int64) int {
	a := address(strings.TrimSpace(challenger))
	if !a.IsValid() {
		panic("boutbook: challenger must be a valid g1 address")
	}
	c := a.String()
	i := bidIndex(g, c, caller)
	if i < 0 {
		panic("boutbook: no pending bid from " + c + " to you")
	}
	if len(g.Bouts) >= maxBouts {
		panic("boutbook: bout cap reached")
	}
	b := g.Bids[i]
	bout := BoutFromBid(b, height)
	bout.ID = g.nextBout
	g.nextBout++
	g.Bouts = append(g.Bouts, bout)
	g.Bids = append(g.Bids[:i], g.Bids[i+1:]...)
	return bout.ID
}

// BoutFromBid is the pure step that turns a two-signature bid into a bout: the
// winner is the higher score, whoever happened to file the claim.
func BoutFromBid(b *Bid, confirmedHeight int64) *Bout {
	out := &Bout{Note: b.Note, Declared: b.Height, Confirmed: confirmedHeight}
	if b.ChallPts > b.RivalPts {
		out.Winner, out.Loser = b.Challenger, b.Rival
		out.WinnerPts, out.LoserPts = b.ChallPts, b.RivalPts
	} else {
		out.Winner, out.Loser = b.Rival, b.Challenger
		out.WinnerPts, out.LoserPts = b.RivalPts, b.ChallPts
	}
	return out
}

// Withdraw pulls back the caller's own unconfirmed bid. The challenger can
// retract a claim; nobody else can retract it for them.
func Withdraw(cur realm, slug, rival string) {
	withdraw(mustLadder(slug), cur.Previous().Address().String(), rival)
}

func withdraw(g *Ladder, caller, rival string) {
	a := address(strings.TrimSpace(rival))
	if !a.IsValid() {
		panic("boutbook: rival must be a valid g1 address")
	}
	i := bidIndex(g, caller, a.String())
	if i < 0 {
		panic("boutbook: no pending bid from you to " + a.String())
	}
	g.Bids = append(g.Bids[:i], g.Bids[i+1:]...)
}

// Ratings derives every standing by replaying the confirmed bouts. Pending bids
// are not part of the replay, so an unconfirmed claim cannot move a rating.
func Ratings(slug string) []Standing {
	return ratings(mustLadder(slug))
}

func ratings(g *Ladder) []Standing {
	type acc struct{ rating, wins, losses, bouts int }
	m := make(map[string]*acc, len(g.Fighters))
	for _, f := range g.Fighters {
		m[f] = &acc{rating: seedRating}
	}
	for _, b := range g.Bouts {
		w, okw := m[b.Winner]
		l, okl := m[b.Loser]
		if !okw || !okl {
			continue
		}
		d := EloDelta(w.rating, l.rating)
		if l.rating-d < floorRating { // the floor: transfer only what exists
			d = l.rating - floorRating
		}
		if d < 0 {
			d = 0
		}
		w.rating += d
		l.rating -= d
		w.wins++
		w.bouts++
		l.losses++
		l.bouts++
	}
	out := make([]Standing, 0, len(g.Fighters))
	for _, f := range g.Fighters {
		a := m[f]
		out = append(out, Standing{Addr: f, Rating: a.rating, Wins: a.wins,
			Losses: a.losses, Bouts: a.bouts})
	}
	return leaderboard(out)
}

// leaderboard orders standings by rating (high first), then by address so that
// equal ratings never make the page order depend on map iteration.
func leaderboard(in []Standing) []Standing {
	out := append([]Standing{}, in...)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			better := out[j].Rating > out[j-1].Rating ||
				(out[j].Rating == out[j-1].Rating && out[j].Addr < out[j-1].Addr)
			if !better {
				break
			}
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// RatingOf is the cheap single-fighter read a client polls after a bout.
func RatingOf(slug, addr string) int {
	for _, s := range Ratings(slug) {
		if s.Addr == addr {
			return s.Rating
		}
	}
	panic("boutbook: not enlisted: " + addr)
}

// FloorShortfall is the number of rating points a winner was entitled to but
// could not take, because the loser was already resting on the floor. It is the
// only place where the ladder's arithmetic diverges from nominal Elo, so a
// reader can see exactly how much the floor has cost instead of guessing whether
// a total looks right.
//
// The total of all ratings is *always* exactly seedRating × fighters — the floor
// transfers less, never evaporates points — so shortfall and conservation are two
// separate facts and both are reported.
func FloorShortfall(slug string) int {
	g := mustLadder(slug)
	rating := make(map[string]int, len(g.Fighters))
	for _, f := range g.Fighters {
		rating[f] = seedRating
	}
	short := 0
	for _, b := range g.Bouts {
		w, okw := rating[b.Winner]
		l, okl := rating[b.Loser]
		if !okw || !okl {
			continue
		}
		nominal := EloDelta(w, l)
		actual := nominal
		if l-actual < floorRating {
			actual = l - floorRating
		}
		if actual < 0 {
			actual = 0
		}
		short += nominal - actual
		rating[b.Winner] = w + actual
		rating[b.Loser] = l - actual
	}
	return short
}

// PendingBids lists the one-sided claims, oldest first, with the block they
// were filed at so a reader can see how long a countersignature has been owed.
func PendingBids(slug string) []Bid {
	g := mustLadder(slug)
	out := make([]Bid, 0, len(g.Bids))
	for _, b := range g.Bids {
		out = append(out, *b)
	}
	return out
}

func LadderCount() int { return len(ladders) }

func FighterCount(slug string) int { return len(mustLadder(slug).Fighters) }

func BoutCount(slug string) int { return len(mustLadder(slug).Bouts) }

func PendingCount(slug string) int { return len(mustLadder(slug).Bids) }

// Render draws the card index, or one card when path names it.
func Render(path string) string {
	var b strings.Builder
	p := strings.Trim(path, "/")
	if p == "" {
		b.WriteString("# BoutBook\n\n")
		b.WriteString("A fight card where **no result counts until both fighters sign it**, and ")
		b.WriteString("no rating is ever stored: every read replays the countersigned bouts through ")
		b.WriteString("integer-only Elo arithmetic. The winner is whoever the score says, not whoever ")
		b.WriteString("filed the claim.\n\n")
		b.WriteString("```\nOpenLadder(cur realm, slug, title string)\n")
		b.WriteString("Enlist(cur realm, slug string)\n")
		b.WriteString("Propose(cur realm, slug, rival string, myScore, theirScore int, note string) int\n")
		b.WriteString("Confirm(cur realm, slug, challenger string) int\n")
		b.WriteString("Withdraw(cur realm, slug, rival string)\n")
		b.WriteString("Ratings(slug string) []Standing\n```\n\n")
		b.WriteString("Seed rating " + strconv.Itoa(seedRating) + ", floor " + strconv.Itoa(floorRating) +
			", K " + strconv.Itoa(eloK) + ". A rating below the floor is impossible; when the floor ")
		b.WriteString("binds, the points a winner could not take are reported as FloorShortfall.\n\n")
		if len(ladders) == 0 {
			b.WriteString("_No ladders yet._\n")
			return b.String()
		}
		b.WriteString("| Card | Title | Fighters | Bouts | Pending | Floor shortfall |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, g := range ladders {
			b.WriteString("| [" + g.Slug + "](/r/" + curPath() + "/" + g.Slug + ") | " +
				escape(g.Title) + " | " + strconv.Itoa(len(g.Fighters)) + " | " +
				strconv.Itoa(len(g.Bouts)) + " | " + strconv.Itoa(len(g.Bids)) + " | " +
				strconv.Itoa(FloorShortfall(g.Slug)) + " |\n")
		}
		return b.String()
	}

	g, ok := ladderBy[p]
	if !ok {
		return "# BoutBook\n\n_No such card: " + escape(p) + "_\n"
	}
	st := Ratings(g.Slug)
	total := 0
	for _, s := range st {
		total += s.Rating
	}
	shortfall := FloorShortfall(g.Slug)

	b.WriteString("# " + escape(g.Title) + "\n\n")
	b.WriteString("- **Card:** `" + g.Slug + "`\n")
	b.WriteString("- **Opened by:** `" + g.Boss + "`\n")
	b.WriteString("- **Fighters:** " + strconv.Itoa(len(g.Fighters)) + "\n")
	b.WriteString("- **Confirmed bouts:** " + strconv.Itoa(len(g.Bouts)) + "\n")
	b.WriteString("- **Pending bids:** " + strconv.Itoa(len(g.Bids)) + "\n")
	b.WriteString("- **Rating total:** " + strconv.Itoa(total) + " (seed " +
		strconv.Itoa(seedRating) + " × " + strconv.Itoa(len(g.Fighters)) +
		", conserved exactly — the floor never destroys points)\n")
	b.WriteString("- **Floor shortfall:** " + strconv.Itoa(shortfall) +
		" points a winner could not take from a fighter already on the floor\n\n")

	b.WriteString("## Standings\n\n| # | Fighter | Rating | W | L | Bouts |\n| --- | --- | --- | --- | --- | --- |\n")
	for i, s := range st {
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + short(s.Addr) + "` | " +
			strconv.Itoa(s.Rating) + " | " + strconv.Itoa(s.Wins) + " | " +
			strconv.Itoa(s.Losses) + " | " + strconv.Itoa(s.Bouts) + " |\n")
	}

	b.WriteString("\n## Awaiting a countersignature\n\n")
	if len(g.Bids) == 0 {
		b.WriteString("_None. Every claim on this card has both signatures._\n")
	} else {
		b.WriteString("| Filed at | Challenger says | Rival | Countersigned? |\n| --- | --- | --- | --- |\n")
		for _, bid := range g.Bids {
			b.WriteString("| " + strconv.FormatInt(bid.Height, 10) + " | `" + short(bid.Challenger) +
				"` " + strconv.Itoa(bid.ChallPts) + "–" + strconv.Itoa(bid.RivalPts) + " `" +
				short(bid.Rival) + "` | no |\n")
		}
	}

	b.WriteString("\n## Confirmed bouts\n\n")
	if len(g.Bouts) == 0 {
		b.WriteString("_None yet._\n")
		return b.String()
	}
	b.WriteString("| # | Winner | Score | Loser | Δ winner | Δ loser | Confirmed at |\n| --- | --- | --- | --- | --- | --- | --- |\n")
	// Replay once more so the table shows the actual point movement per bout.
	cur := make(map[string]int, len(g.Fighters))
	for _, f := range g.Fighters {
		cur[f] = seedRating
	}
	first := 0
	if len(g.Bouts) > renderBouts {
		first = len(g.Bouts) - renderBouts
	}
	for i, bt := range g.Bouts {
		wr, lr := cur[bt.Winner], cur[bt.Loser]
		d := EloDelta(wr, lr)
		if lr-d < floorRating {
			d = lr - floorRating
		}
		if d < 0 {
			d = 0
		}
		cur[bt.Winner] = wr + d
		cur[bt.Loser] = lr - d
		if i < first {
			continue
		}
		b.WriteString("| " + strconv.Itoa(bt.ID) + " | `" + short(bt.Winner) + "` | " +
			strconv.Itoa(bt.WinnerPts) + "–" + strconv.Itoa(bt.LoserPts) + " | `" +
			short(bt.Loser) + "` | +" + strconv.Itoa(d) + " | −" + strconv.Itoa(d) + " | " +
			strconv.FormatInt(bt.Confirmed, 10) + " |\n")
	}
	return b.String()
}

func mustLadder(slug string) *Ladder {
	g, ok := ladderBy[slug]
	if !ok {
		panic("boutbook: no such ladder: " + slug)
	}
	return g
}

func fighterIndex(g *Ladder, addr string) int {
	for i, f := range g.Fighters {
		if f == addr {
			return i
		}
	}
	return -1
}

// bidIndex finds the pending bid filed by from against to.
func bidIndex(g *Ladder, from, to string) int {
	for i, b := range g.Bids {
		if b.Challenger == from && b.Rival == to {
			return i
		}
	}
	return -1
}

// insertSorted keeps Fighters in address order; the slice is at most 64 long, so
// an insertion is cheaper than importing a sort and stable by construction.
func insertSorted(list []string, s string) []string {
	out := make([]string, 0, len(list)+1)
	placed := false
	for _, v := range list {
		if !placed && s < v {
			out = append(out, s)
			placed = true
		}
		out = append(out, v)
	}
	if !placed {
		out = append(out, s)
	}
	return out
}

func checkSlug(slug string) string {
	if len(slug) == 0 || len(slug) > maxSlugLen {
		return "boutbook: slug must be 1..32 bytes"
	}
	for _, c := range slug {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			return "boutbook: slug may only contain a-z, 0-9 and -"
		}
	}
	if slug[0] == '-' || slug[len(slug)-1] == '-' {
		return "boutbook: slug may not start or end with -"
	}
	return ""
}

func short(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:10] + "…" + addr[len(addr)-4:]
}

func escape(s string) string {
	r := strings.NewReplacer("|", "\\|", "\n", " ")
	return r.Replace(s)
}

// curPath is the realm's own path, so index links resolve to this deployment
// instead of a hardcoded one.
func curPath() string {
	return unsafe.CurrentRealm().PkgPath()
}
