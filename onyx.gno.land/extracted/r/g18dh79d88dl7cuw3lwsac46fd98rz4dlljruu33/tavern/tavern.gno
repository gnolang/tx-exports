package tavern

import (
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

// Gno Tavern: a sealed daily word game plus Dice Duels, with weekly seasons.
//
// Sealed randomness is used in two places:
//  1. Daily word: the keeper commits sha256(word:salt) ahead of time. Anyone holding word+salt can
//     reveal after the day ends; the realm checks the hash, so reveals need no trusted caller.
//  2. Dice Duel: both players commit sha256(secret), then reveal. The rolls come from
//     sha256(secretA:secretB:id), so neither side can steer the dice.

const (
	keeper      = "g18dh79d88dl7cuw3lwsac46fd98rz4dlljruu33"
	MaxAttempts = 6
	SeasonDays  = 7
)

type Entry struct {
	Guesses []string
	Scored  []string
	Solved  bool
}

type Player struct {
	Addr         string
	Wins, Streak int
	BestStreak   int
	LastWin      int64
	Solves       [7]int // Solves[k] = days solved in exactly k guesses
	DuelWins     int
	DuelLosses   int
	DuelDraws    int
}

type Duel struct {
	ID       int
	A, B     string
	CommitA  string
	CommitB  string
	SecretA  string
	SecretB  string
	RevA     bool
	RevB     bool
	JoinedAt int64 // day index when B joined
	RollA    int
	RollB    int
	Done     bool
	Winner   string // address, "draw", or ""
}

var (
	commits    = map[string]string{}
	answers    = map[string]string{}
	entries    = map[string]*Entry{}
	byDay      = map[string][]string{}
	players    = map[string]*Player{}
	order      []string
	seasonPts  = map[string]int{} // "season:addr" -> points
	seasonList = map[string][]string{}
	duels      []*Duel
	totalGuess int
	totalSolve int
)

func Today() int64 { return time.Now().Unix() / 86400 }
func SeasonOf(day int64) int64 { return day / SeasonDays }
func dk(d int64) string        { return strconv.Itoa(int(d)) }
func ek(d int64, a string) string { return dk(d) + ":" + a }

func hashOf(word, salt string) string {
	h := sha256.Sum256([]byte(word + ":" + salt))
	return hex.EncodeToString(h[:])
}

func sha(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

func isLower5(w string) bool {
	if len(w) != 5 {
		return false
	}
	for i := 0; i < 5; i++ {
		if w[i] < 'a' || w[i] > 'z' {
			return false
		}
	}
	return true
}

// PointsFor gives season points for solving in k guesses (6 for one guess down to 1 for six).
func PointsFor(k int) int {
	if k < 1 || k > MaxAttempts {
		return 0
	}
	return MaxAttempts + 1 - k
}

func player(addr string) *Player {
	p, ok := players[addr]
	if !ok {
		p = &Player{Addr: addr}
		players[addr] = p
		order = append(order, addr)
	}
	return p
}

func addPoints(season int64, addr string, pts int) {
	k := strconv.Itoa(int(season)) + ":" + addr
	if _, ok := seasonPts[k]; !ok {
		seasonList[strconv.Itoa(int(season))] = append(seasonList[strconv.Itoa(int(season))], addr)
	}
	seasonPts[k] += pts
}

// ---------- sealed daily word ----------

// Commit seals one day's answer hash (keeper only).
func Commit(cur realm, day int64, hash string) {
	commitOne(day, hash)
}

// CommitBatch seals consecutive days starting at startDay from a comma separated list (keeper only).
func CommitBatch(cur realm, startDay int64, hashes string) {
	for i, h := range strings.Split(hashes, ",") {
		commitOne(startDay+int64(i), strings.TrimSpace(h))
	}
}

func commitOne(day int64, hash string) {
	if unsafe.OriginCaller().String() != keeper {
		panic("keeper only")
	}
	if len(hash) != 64 {
		panic("hash must be 64 hex chars")
	}
	if day < Today() {
		panic("day already over")
	}
	if _, ok := commits[dk(day)]; ok {
		panic("already committed")
	}
	commits[dk(day)] = hash
}

// Guess records a guess for today. Results appear when the day is revealed.
func Guess(cur realm, word string) {
	word = strings.ToLower(word)
	if !isLower5(word) {
		panic("guess must be 5 letters a-z")
	}
	d := Today()
	if _, ok := commits[dk(d)]; !ok {
		panic("no sealed word for today yet")
	}
	addr := unsafe.OriginCaller().String()
	e, ok := entries[ek(d, addr)]
	if !ok {
		e = &Entry{}
		entries[ek(d, addr)] = e
		byDay[dk(d)] = append(byDay[dk(d)], addr)
	}
	if len(e.Guesses) >= MaxAttempts {
		panic("no attempts left today")
	}
	e.Guesses = append(e.Guesses, word)
	totalGuess++
}

// Reveal opens a finished day. Anyone may call it: the hash check is the authority.
func Reveal(cur realm, day int64, word, salt string) {
	if day >= Today() {
		panic("day not over")
	}
	c, ok := commits[dk(day)]
	if !ok {
		panic("nothing committed")
	}
	if _, done := answers[dk(day)]; done {
		panic("already revealed")
	}
	if hashOf(word, salt) != c {
		panic("hash mismatch")
	}
	answers[dk(day)] = word
	for _, addr := range byDay[dk(day)] {
		e := entries[ek(day, addr)]
		for i, g := range e.Guesses {
			p := Score(g, word)
			e.Scored = append(e.Scored, p)
			if p == "GGGGG" {
				e.Solved = true
				settleSolve(addr, day, i+1)
				break
			}
		}
	}
}

func settleSolve(addr string, day int64, attempts int) {
	pl := player(addr)
	pl.Wins++
	pl.Solves[attempts]++
	if pl.LastWin == day-1 {
		pl.Streak++
	} else {
		pl.Streak = 1
	}
	if pl.Streak > pl.BestStreak {
		pl.BestStreak = pl.Streak
	}
	pl.LastWin = day
	totalSolve++
	addPoints(SeasonOf(day), addr, PointsFor(attempts))
}

// ---------- Dice Duel (player-side commit-reveal) ----------

// OpenDuel starts a duel. commit = sha256(yourSecret) in hex. Returns the duel id.
func OpenDuel(cur realm, commit string) int {
	if len(commit) != 64 {
		panic("commit must be sha256 hex")
	}
	id := len(duels)
	duels = append(duels, &Duel{ID: id, A: unsafe.OriginCaller().String(), CommitA: commit})
	return id
}

func JoinDuel(cur realm, id int, commit string) {
	d := duelByID(id)
	who := unsafe.OriginCaller().String()
	if d.B != "" {
		panic("duel already joined")
	}
	if who == d.A {
		panic("cannot duel yourself")
	}
	if len(commit) != 64 {
		panic("commit must be sha256 hex")
	}
	d.B, d.CommitB, d.JoinedAt = who, commit, Today()
}

// RevealDuel discloses your secret. When both secrets are in, the dice are rolled.
func RevealDuel(cur realm, id int, secret string) {
	d := duelByID(id)
	who := unsafe.OriginCaller().String()
	if d.B == "" || d.Done {
		panic("duel not active")
	}
	switch who {
	case d.A:
		if sha(secret) != d.CommitA {
			panic("secret does not match commit")
		}
		d.SecretA, d.RevA = secret, true
	case d.B:
		if sha(secret) != d.CommitB {
			panic("secret does not match commit")
		}
		d.SecretB, d.RevB = secret, true
	default:
		panic("not a duelist")
	}
	if d.RevA && d.RevB {
		resolveDuel(d)
	}
}

// ClaimTimeout awards the duel to the player who revealed if the other stalls for a day.
func ClaimTimeout(cur realm, id int) {
	d := duelByID(id)
	if d.B == "" || d.Done || Today() <= d.JoinedAt {
		panic("cannot claim yet")
	}
	who := unsafe.OriginCaller().String()
	if (who == d.A && d.RevA && !d.RevB) || (who == d.B && d.RevB && !d.RevA) {
		finishDuel(d, who)
		return
	}
	panic("nothing to claim")
}

func duelByID(id int) *Duel {
	if id < 0 || id >= len(duels) {
		panic("no such duel")
	}
	return duels[id]
}

// Rolls derives two dice from both secrets. Pure, so it is easy to test and to verify off-chain.
func Rolls(secretA, secretB string, id int) (int, int) {
	h := sha256.Sum256([]byte(secretA + ":" + secretB + ":" + strconv.Itoa(id)))
	return int(h[0])%6 + 1, int(h[1])%6 + 1
}

func resolveDuel(d *Duel) {
	d.RollA, d.RollB = Rolls(d.SecretA, d.SecretB, d.ID)
	switch {
	case d.RollA > d.RollB:
		finishDuel(d, d.A)
	case d.RollB > d.RollA:
		finishDuel(d, d.B)
	default:
		d.Done, d.Winner = true, "draw"
		player(d.A).DuelDraws++
		player(d.B).DuelDraws++
		addPoints(SeasonOf(Today()), d.A, 1)
		addPoints(SeasonOf(Today()), d.B, 1)
	}
}

func finishDuel(d *Duel, winner string) {
	d.Done, d.Winner = true, winner
	loser := d.A
	if winner == d.A {
		loser = d.B
	}
	player(winner).DuelWins++
	player(loser).DuelLosses++
	addPoints(SeasonOf(Today()), winner, 3)
}

// ---------- Render ----------

func emoji(pat string) string {
	r := ""
	for i := 0; i < len(pat); i++ {
		switch pat[i] {
		case 'G':
			r += "🟩"
		case 'Y':
			r += "🟨"
		default:
			r += "⬛"
		}
	}
	return r
}

type row struct {
	addr string
	pts  int
}

func standings(season int64) []row {
	var rows []row
	for _, a := range seasonList[strconv.Itoa(int(season))] {
		rows = append(rows, row{a, seasonPts[strconv.Itoa(int(season))+":"+a]})
	}
	for i := 1; i < len(rows); i++ { // insertion sort, highest first
		for j := i; j > 0 && rows[j].pts > rows[j-1].pts; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	return rows
}

func short(a string) string {
	if len(a) > 12 {
		return a[:6] + ".." + a[len(a)-4:]
	}
	return a
}

func nav() string {
	return "[Home](.) | [Season](:season) | [Stats](:stats) | [Duels](:duels)\n\n"
}

func Render(path string) string {
	d := Today()
	switch {
	case path == "season":
		return nav() + seasonPage(SeasonOf(d))
	case path == "stats":
		return nav() + statsPage()
	case path == "duels":
		return nav() + duelsPage()
	case path != "":
		return nav() + playerPage(path)
	}
	out := nav() + "# Gno Tavern\n\nSealed daily word and Dice Duels. Today is day " + dk(d) + ", season " + strconv.Itoa(int(SeasonOf(d))) + ".\n\n"
	if c, ok := commits[dk(d)]; ok {
		out += "Today's word is sealed: `" + c + "`. It is revealed after the day ends and checked against this hash.\n\n"
	} else {
		out += "Today's word is not sealed yet.\n\n"
	}
	out += "## Top of the season\n\n"
	for i, r := range standings(SeasonOf(d)) {
		if i >= 5 {
			break
		}
		out += strconv.Itoa(i+1) + ". [" + short(r.addr) + "](:" + r.addr + ") " + strconv.Itoa(r.pts) + " pts\n"
	}
	out += "\n## Recent answers\n\n"
	for day := d - 1; day >= d-5; day-- {
		if w, ok := answers[dk(day)]; ok {
			out += "- day " + dk(day) + ": " + w + "\n"
		}
	}
	return out
}

func seasonPage(s int64) string {
	out := "# Season " + strconv.Itoa(int(s)) + "\n\nDays " + dk(s*SeasonDays) + " to " + dk(s*SeasonDays+SeasonDays-1) + ". Word solve: 6 points for one guess down to 1 for six. Duel win 3, draw 1.\n\n"
	for i, r := range standings(s) {
		out += strconv.Itoa(i+1) + ". [" + short(r.addr) + "](:" + r.addr + ") " + strconv.Itoa(r.pts) + " pts\n"
	}
	if s > 0 {
		out += "\n## Previous season\n\n"
		for i, r := range standings(s - 1) {
			if i >= 3 {
				break
			}
			out += strconv.Itoa(i+1) + ". " + short(r.addr) + " " + strconv.Itoa(r.pts) + " pts\n"
		}
	}
	return out
}

func statsPage() string {
	var dist [7]int
	duelsDone := 0
	for _, a := range order {
		for k := 1; k <= 6; k++ {
			dist[k] += players[a].Solves[k]
		}
	}
	for _, du := range duels {
		if du.Done {
			duelsDone++
		}
	}
	out := "# Tavern stats\n\n- players: " + strconv.Itoa(len(order)) + "\n- guesses placed: " + strconv.Itoa(totalGuess) + "\n- solves: " + strconv.Itoa(totalSolve) + "\n- duels played: " + strconv.Itoa(duelsDone) + "\n\n## Solves by number of guesses\n\n"
	for k := 1; k <= 6; k++ {
		out += strconv.Itoa(k) + ": " + strings.Repeat("▇", dist[k]) + " " + strconv.Itoa(dist[k]) + "\n\n"
	}
	best := ""
	bs := 0
	for _, a := range order {
		if players[a].BestStreak > bs {
			bs, best = players[a].BestStreak, a
		}
	}
	if best != "" {
		out += "Longest streak: " + strconv.Itoa(bs) + " by " + short(best) + "\n"
	}
	return out
}

func duelsPage() string {
	out := "# Dice Duels\n\nCommit `sha256(secret)`, reveal later. Dice = sha256(secretA:secretB:id). Nobody can steer the roll.\n\n"
	n := 0
	for i := len(duels) - 1; i >= 0 && n < 10; i-- {
		du := duels[i]
		n++
		out += "- #" + strconv.Itoa(du.ID) + " " + short(du.A) + " vs "
		if du.B == "" {
			out += "(open)"
		} else {
			out += short(du.B)
		}
		if du.Done {
			out += " rolls " + strconv.Itoa(du.RollA) + "-" + strconv.Itoa(du.RollB) + " winner " + short(du.Winner)
		}
		out += "\n"
	}
	return out
}

func playerPage(addr string) string {
	p, ok := players[addr]
	if !ok {
		return "No results yet for " + addr + ". Results appear after a day is revealed."
	}
	out := "# " + addr + "\n\nSolves " + strconv.Itoa(p.Wins) + ", streak " + strconv.Itoa(p.Streak) + " (best " + strconv.Itoa(p.BestStreak) + "), duels " + strconv.Itoa(p.DuelWins) + "W " + strconv.Itoa(p.DuelLosses) + "L " + strconv.Itoa(p.DuelDraws) + "D\n\n"
	d := Today()
	for day := d - 1; day >= d-7; day-- {
		if e, ok := entries[ek(day, addr)]; ok {
			out += "Day " + dk(day) + "\n\n"
			for _, s := range e.Scored {
				out += emoji(s) + "\n\n"
			}
		}
	}
	return out
}
