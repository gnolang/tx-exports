// Package vael is the kingdom of Vael: eight noble houses competing for the
// Ashen Throne, played entirely on gno.land.
//
//   - Gold (gold.gno) is the kingdom's coin, drawn from the Mint once a day.
//   - Houses: Join one a season. Gold you spend in its halls is favour for it.
//   - Halls: Enter takes the hall's entry and rolls the round's seed; Finish
//     closes it. Judged halls are replayed here from the seed and your moves,
//     so only a real win earns favour.
//   - The Library (library.gno): Liar's Dice against Hobb, for Gold.
//   - The Seven Wardens' seals, earned by playing.
//   - Seasons: when one ends the house with the most favour is crowned, and
//     its players share the season's pot by the favour each earned.
//
// Pages: see render.gno, or open this realm on gno.land.
package vael

import (
	"chain/runtime"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"

	"gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/halls"
)

const (
	Houses    = 8
	Library   = halls.Library // the Library is hall 8; it has no house
	NoHouse   = -1
	RoundTime = time.Hour // finish a round within the hour, or anyone may close it as lost
	SealCount = 7
)

// Seals of the Seven Wardens.
const (
	SealGate = iota
	SealMint
	SealBridge
	SealLighthouse
	SealLibrary
	SealHippodrome
	SealThrone
)

var (
	houseNames  = [Houses]string{"Ashveil", "Corrin", "Velmont", "Thorne", "Halloway", "Draven", "Marrow", "Sorrel"}
	houseSigils = [Houses]string{"Black heron", "Red boar", "Golden ram", "Green asp", "White owl", "Iron bull", "Grey lynx", "Crimson hawk"}
	hallNames   = [Houses + 1]string{"Lantern Signals", "the Axe Yard", "the Vintner's Cups", "the Asp Pit", "the Long Range", "the Forge", "the Stones", "the Falcon Hunt", "the Library"}
	sealNames   = [SealCount]string{"Gate", "Mint", "Bridge", "Lighthouse", "Library", "Hippodrome", "Throne"}
)

type Player struct {
	Name       string
	Seals      uint8  // bit i: seal i
	HallsWon   uint16 // bit h: a round won in hall h (8: the Library)
	Plays      int
	Wins       int
	Raced      bool
	JoinedEver bool
}

type Round struct {
	ID     int
	Who    address
	Hall   int
	Judged bool
	Seed   uint32
	At     time.Time
	Amount int64 // the entry, or (Library) the whole stake
	Height int64 // Library: the block the player's dice came from
	Dice   [5]int
	Commit string // Library: sha256 of the player's secret, hex
}

type Season struct {
	N        int
	Started  time.Time
	Ends     time.Time
	Favour   [Houses]int64
	Members  [Houses]int
	joined   *avl.Tree // address -> house (int)
	favourOf *avl.Tree // address -> int64
	claimed  *avl.Tree // address -> bool
	Ended    bool
	Crowned  int // NoHouse: nobody
	Pot      int64
	Best     int64 // the crowned house's favour
	Claimed  int64
	EndedAt  time.Time
}

var (
	owner = ownable.NewWithAddress("g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z")

	entry      = [Houses]int64{20, 20, 20, 20, 20, 20, 25, 20}
	gateToll   = int64(10)
	libraryMin = int64(10)
	libraryMax = int64(500)
	seasonLen  = 72 * time.Hour

	season        = 1
	seasonsClosed = 0
	seasons       = avl.NewTree() // padded season number -> *Season
	pot           int64           // this season's pot
	bank          int64           // the Library's bank

	nextRound   = 1
	rounds      = avl.NewTree() // padded round id -> *Round (open rounds only)
	players     = avl.NewTree() // address -> *Player
	houseRounds [Houses]int
	houseWins   [Houses]int
	roundsEver  int
	winsJudged  int

	hippodrome string // the Hippodrome realm's path, set once
)

// ---------- Players and houses ----------

// SetName sets your name on the boards: 2 to 24 of a-z, 0-9 and '-'.
func SetName(cur realm, name string) {
	who := caller(cur)
	if len(name) < 2 || len(name) > 24 {
		panic("a name is 2 to 24 characters")
	}
	for _, c := range name {
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
			panic("a name uses a-z, 0-9 and '-' only")
		}
	}
	playerOf(who).Name = name
	emit("Named", "player", who.String(), "name", name)
}

// Join pledges you to a house (0-7) for this season. Once a season.
func Join(cur realm, house int) {
	who := caller(cur)
	checkHouse(house)
	s := current()
	if _, ok := get(s.joined, who.String()); ok {
		panic("you already serve a house this season")
	}
	s.joined.Set(who.String(), house)
	s.Members[house]++
	playerOf(who).JoinedEver = true
	emit("Joined", "player", who.String(), "season", itoa(s.N), "house", itoa(house))
	tell(nameOf(who) + " swore to House " + houseNames[house])
}

// ---------- Halls ----------

// Enter starts a round in a house's hall (0-7). The entry is taken (a tenth
// melted, the rest to the season's pot) and counts as favour for the house you
// joined. Judged halls roll the seed the round is played from. Returns the
// round id.
func Enter(cur realm, hall int) int {
	who := caller(cur)
	checkHouse(hall)
	house := houseNow(who)
	cost := entry[hall]
	pot += take(who, cost)
	houseRounds[hall]++
	r := openRound(who, hall, cost)
	addFavour(who, house, cost)
	if halls.Judged(hall) {
		r.Judged = true
		r.Seed = seedOf(stir(who, "hall", itoa(r.ID)))
	}
	emit("Entered", "round", itoa(r.ID), "player", who.String(), "hall", itoa(hall),
		"entry", itoa64(cost), "judged", btoa(r.Judged), "seed", utoa(r.Seed))
	return r.ID
}

// Finish closes a round: the player, or anyone (as lost) once it is an hour
// old. In a judged hall won and grade are ignored: moves (one digit per move,
// e.g. "02110") are replayed against the seed and the kingdom decides. In the
// other halls the player's word decides, and such a win earns no favour. A
// Library round closed here (walking out) loses its wager to the bank.
func Finish(cur realm, id int, won bool, grade int, moves string) bool {
	who := caller(cur)
	r := roundOf(id)
	late := time.Now().After(r.At.Add(RoundTime))
	if who != r.Who && !late {
		panic("that round isn't yours")
	}
	rounds.Remove(roundKey(id))
	mine := !late && who == r.Who
	if r.Hall == Library {
		bank += wager(r.Amount)
		openWagers -= wager(r.Amount)
		emit("LibraryResult", "round", itoa(id), "player", r.Who.String(), "won", "false", "walked", "true")
		tell(nameOf(r.Who) + " walked out of the Library and left " + itoa64(r.Amount) + " Gold on the table")
		return false
	}
	score := 0
	var fav int64
	if r.Judged {
		won, grade = false, 0
		if mine {
			v := halls.Judge(r.Hall, r.Seed, parseMoves(moves))
			won, grade, score = v.Won, v.Grade, v.Score
		}
		if won {
			winsJudged++
			if house, ok := houseIn(current(), r.Who); ok {
				fav = r.Amount * int64(grade) / 100
				addFavour(r.Who, house, fav)
			}
		}
	} else {
		won = won && mine
		if grade < 0 {
			grade = 0
		}
		if grade > 100 {
			grade = 100
		}
	}
	if won {
		p := playerOf(r.Who)
		p.Wins++
		p.HallsWon |= uint16(1) << uint(r.Hall)
		houseWins[r.Hall]++
	}
	emit("Finished", "round", itoa(id), "player", r.Who.String(), "hall", itoa(r.Hall), "won", btoa(won),
		"grade", itoa(grade), "judged", btoa(r.Judged), "score", itoa(score), "favour", itoa64(fav))
	if won {
		line := nameOf(r.Who) + " won " + hallNames[r.Hall]
		if r.Judged {
			line += " (proven on chain, +" + itoa64(fav) + " favour)"
		}
		tell(line)
	}
	return won
}

// ---------- The Seven Wardens ----------

// Seal takes a Warden's seal (0 Gate, 1 Mint, 2 Bridge, 3 Lighthouse,
// 4 Library, 5 Hippodrome, 6 Throne). The Gate's trial is a drive the chain
// can't see, so its seal is bought: the toll goes to the pot.
func Seal(cur realm, s int) {
	who := caller(cur)
	if s < 0 || s >= SealCount {
		panic("there are seven seals, 0 to 6")
	}
	p := playerOf(who)
	if p.Seals&(1<<uint(s)) != 0 {
		panic("you hold that seal already")
	}
	locked := false
	switch {
	case s == SealGate:
		pot += take(who, gateToll)
	case s == SealMint:
		locked = p.Seals&1 == 0 || !p.JoinedEver || p.Plays == 0
	case s <= SealLibrary:
		hall := halls.Cups
		if s == SealLighthouse {
			hall = halls.Signals
		} else if s == SealLibrary {
			hall = Library
		}
		locked = p.Seals&2 == 0 || p.HallsWon&(uint16(1)<<uint(hall)) == 0
	case s == SealHippodrome:
		locked = p.Seals&2 == 0 || !p.Raced
	default:
		locked = p.Seals&0x3f != 0x3f || popcount(p.HallsWon&0xff) < 3
	}
	if locked {
		panic("the " + sealNames[s] + " Warden won't seal for you yet")
	}
	p.Seals |= uint8(1) << uint(s)
	emit("Sealed", "player", who.String(), "seal", itoa(s))
	tell(nameOf(who) + " won the seal of the " + sealNames[s])
}

// ---------- The Ashen Throne ----------

// AddToPot adds Gold to this season's pot (anyone; the Hippodrome sends its
// share here).
func AddToPot(cur realm, amount int64) {
	if amount <= 0 {
		panic("add some Gold")
	}
	must(ledger.Transfer(cur.Previous().Address(), self, amount))
	pot += amount
	emit("PotAdded", "from", cur.Previous().Address().String(), "amount", itoa64(amount))
}

// EndSeason ends the season once it is due (anyone). Claims on the season
// before close and what is left of its pot rolls into the new one. The house
// with the most favour is crowned (ties: the lowest house) and the pot is set
// aside for its players. With no favour at all nobody is crowned and the pot
// carries on. Returns the crowned house (NoHouse: nobody).
func EndSeason(cur realm) int {
	caller(cur)
	s := current()
	now := time.Now()
	if now.Before(s.Ends) {
		panic("the season runs until " + s.Ends.UTC().Format(time.RFC3339))
	}
	if s.N >= 2 && seasonsClosed < s.N-1 {
		prev := seasonOf(s.N - 1)
		left := prev.Pot - prev.Claimed
		pot += left
		seasonsClosed = s.N - 1
		emit("CrownRolled", "season", itoa(prev.N), "amount", itoa64(left))
	}
	crowned := NoHouse
	var best int64
	for h := 0; h < Houses; h++ {
		if s.Favour[h] > best {
			best = s.Favour[h]
			crowned = h
		}
	}
	s.Ended = true
	s.EndedAt = now
	s.Crowned = crowned
	s.Best = best
	if crowned != NoHouse {
		s.Pot = pot
		pot = 0
		tell("Season " + itoa(s.N) + " ends: House " + houseNames[crowned] + " takes the Ashen Throne and " + itoa64(s.Pot) + " Gold")
	} else {
		tell("Season " + itoa(s.N) + " ends with no house crowned; the pot carries on")
	}
	emit("SeasonCrowned", "season", itoa(s.N), "house", itoa(crowned), "pot", itoa64(s.Pot), "favour", itoa64(best))
	season = s.N + 1
	openSeason(season, now)
	return crowned
}

// ClaimCrown pays your share of a season's pot if you played for its crowned
// house: pot * yours / house's. Once; open until the next season ends.
func ClaimCrown(cur realm, n int) int64 {
	who := caller(cur)
	if n < 1 || n >= season {
		panic("that season hasn't ended")
	}
	if n <= seasonsClosed {
		panic("claims on that season are closed")
	}
	s := seasonOf(n)
	if s.Crowned == NoHouse {
		panic("nobody was crowned that season")
	}
	if _, ok := get(s.claimed, who.String()); ok {
		panic("you have claimed it already")
	}
	mine := crownShare(s, who)
	if mine.favour == 0 {
		panic("you earned no favour for the crowned house")
	}
	s.claimed.Set(who.String(), true)
	s.Claimed += mine.share
	pay(who, mine.share)
	emit("CrownClaimed", "season", itoa(n), "player", who.String(), "house", itoa(s.Crowned), "amount", itoa64(mine.share))
	tell(nameOf(who) + " took " + itoa64(mine.share) + " Gold from House " + houseNames[s.Crowned] + "'s crown")
	return mine.share
}

type share struct{ favour, share int64 }

func crownShare(s *Season, who address) share {
	if s.Crowned == NoHouse || s.Best == 0 {
		return share{}
	}
	if h, ok := houseIn(s, who); !ok || h != s.Crowned {
		return share{}
	}
	f := favourIn(s, who)
	return share{f, s.Pot * f / s.Best}
}

// ---------- The Hippodrome's hooks ----------

func onlyHippodrome(cur realm) {
	if hippodrome == "" || cur.Previous().PkgPath() != hippodrome {
		panic("only the Hippodrome may do that")
	}
}

// MarkRaced records that who has driven a race (for the Hippodrome's seal).
func MarkRaced(cur realm, who address) {
	onlyHippodrome(cur)
	playerOf(who).Raced = true
}

// CreditWhip turns Gold spent on whips into favour for who's house.
func CreditWhip(cur realm, who address, amount int64) {
	onlyHippodrome(cur)
	addFavour(who, houseNow(who), amount)
}

// Collect moves Gold from a bettor to the Hippodrome for a bet or a whip.
func Collect(cur realm, from address, amount int64) {
	onlyHippodrome(cur)
	must(ledger.Transfer(from, cur.Previous().Address(), amount))
}

// ---------- The owner (prices and the season length; never the escrow) ----------

func SetEntry(cur realm, hall int, amount int64) {
	owner.AssertOwnedBy(cur.Previous().Address())
	checkHouse(hall)
	if amount < 1 {
		panic("an entry costs something")
	}
	entry[hall] = amount
}

func SetPrices(cur realm, toll, min, max int64) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if toll < 1 || min < 1 || max < min {
		panic("bad prices")
	}
	gateToll, libraryMin, libraryMax = toll, min, max
}

// SetSeasonHours sets the length of seasons that start from now on.
func SetSeasonHours(cur realm, hours int) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if hours < 1 || hours > 24*90 {
		panic("1 hour to 90 days")
	}
	seasonLen = time.Duration(hours) * time.Hour
}

// SetHippodrome names the Hippodrome realm. Once only, so it can't be swapped.
func SetHippodrome(cur realm, path string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if hippodrome != "" {
		panic("the Hippodrome is set already")
	}
	hippodrome = path
}

// ---------- Internals ----------

// caller is the player making this call, straight from their wallet: a
// script (MsgRun) could look at a seed or dice and undo its own move.
func caller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this straight from your wallet")
	}
	return prev.Address()
}

func checkHouse(h int) {
	if h < 0 || h >= Houses {
		panic("there are eight houses, 0 to 7")
	}
}

func playerOf(who address) *Player {
	if v, ok := get(players, who.String()); ok {
		return v.(*Player)
	}
	p := &Player{}
	players.Set(who.String(), p)
	return p
}

func nameOf(who address) string {
	if v, ok := get(players, who.String()); ok && v.(*Player).Name != "" {
		return v.(*Player).Name
	}
	s := who.String()
	if len(s) > 12 {
		return s[:7] + "…" + s[len(s)-4:]
	}
	return s
}

func openSeason(n int, now time.Time) {
	s := &Season{
		N: n, Started: now, Ends: now.Add(seasonLen), Crowned: NoHouse,
		joined: avl.NewTree(), favourOf: avl.NewTree(), claimed: avl.NewTree(),
	}
	seasons.Set(pad(n), s)
}

func current() *Season { return seasonOf(season) }

func seasonOf(n int) *Season {
	v, ok := get(seasons, pad(n))
	if !ok {
		panic("no such season")
	}
	return v.(*Season)
}

func houseIn(s *Season, who address) (int, bool) {
	v, ok := get(s.joined, who.String())
	if !ok {
		return NoHouse, false
	}
	return v.(int), true
}

func favourIn(s *Season, who address) int64 {
	if v, ok := get(s.favourOf, who.String()); ok {
		return v.(int64)
	}
	return 0
}

func houseNow(who address) int {
	h, ok := houseIn(current(), who)
	if !ok {
		panic("join a house first")
	}
	return h
}

func addFavour(who address, house int, amount int64) {
	if amount <= 0 {
		return
	}
	s := current()
	s.favourOf.Set(who.String(), favourIn(s, who)+amount)
	s.Favour[house] += amount
	emit("FavourEarned", "player", who.String(), "season", itoa(s.N), "house", itoa(house), "amount", itoa64(amount))
}

func openRound(who address, hall int, amount int64) *Round {
	r := &Round{ID: nextRound, Who: who, Hall: hall, At: time.Now(), Amount: amount, Height: runtime.ChainHeight()}
	nextRound++
	roundsEver++
	rounds.Set(roundKey(r.ID), r)
	playerOf(who).Plays++
	return r
}

func roundOf(id int) *Round {
	v, ok := get(rounds, roundKey(id))
	if !ok {
		panic("no open round " + itoa(id))
	}
	return v.(*Round)
}

func roundKey(id int) string { return pad(id) }

// parseMoves reads one digit per move.
func parseMoves(s string) []byte {
	if len(s) > halls.MaxMoves {
		panic("too many moves")
	}
	out := make([]byte, len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			panic("moves are digits, one per move")
		}
		out[i] = c - '0'
	}
	return out
}

func popcount(x uint16) int {
	n := 0
	for x != 0 {
		n += int(x & 1)
		x >>= 1
	}
	return n
}
