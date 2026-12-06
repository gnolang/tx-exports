package waxword

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/fivewords/v1"
	wp "gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/wordplay/v1"
)

// Duel outcomes.
const (
	OutSolved    = "solved"    // challenger found the word: challenger wins
	OutStumped   = "stumped"   // six honest misses: setter wins
	OutLiar      = "liar"      // a false mark was caught at unseal: challenger wins
	OutForfeit   = "forfeit"   // setter went silent for 24h: challenger wins
	OutConceded  = "conceded"  // setter unsealed mid-game: challenger wins
	OutAbandoned = "abandoned" // challenger went silent for 24h: setter wins
	OutCancelled = "cancelled" // unsealed before anyone guessed: no result
)

// Duel is a commit-reveal game between a setter and a challenger.
type Duel struct {
	ID         uint64
	Setter     address
	Challenger address // empty while the duel is open to anyone
	Commitment string  // hex sha256("waxword:v1:" + word + ":" + salt)
	Clue       string
	Guesses    []string
	Marks      []string // the setter's claims; "" = waiting for a verdict
	Word       string   // set at unseal
	Outcome    string   // empty until settled
	LieRound   int      // 1-based round of the first false mark, 0 if none
	Created    int64    // height
	LastMove   int64    // unix time of the last move by either side
	Settled    int64    // height
}

var (
	duels    = avl.NewTree() // duelKey -> *Duel
	lastDuel uint64
)

// Seal opens a duel. commitment is hex(sha256("waxword:v1:" + word + ":" +
// salt)) computed OFF-chain (the web player does it in your browser, or
// `printf 'waxword:v1:%s:%s' word salt | sha256sum`). challenger is an
// address, or "" to let anyone take the duel. clue is optional (max 60).
// Keep the salt: you need it to unseal.
func Seal(cur realm, commitment, challenger, clue string) uint64 {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	c, err := wp.NormalizeCommitment(commitment)
	must(err)
	var ch address
	if challenger != "" {
		ch = address(challenger)
		if !ch.IsValid() {
			panic("challenger must be a valid address, or empty for an open duel")
		}
		if ch == caller {
			panic("you cannot duel yourself")
		}
	}
	lastDuel++
	d := &Duel{
		ID:         lastDuel,
		Setter:     caller,
		Challenger: ch,
		Commitment: c,
		Clue:       mustText(clue, MaxClueLen),
		Created:    runtime.ChainHeight(),
		LastMove:   time.Now().Unix(),
	}
	duels.Set(duelKey(d.ID), d)
	getPlayer(caller).DuelsSet++
	chain.Emit("Seal", "duel", u64(d.ID), "by", caller.String())
	return d.ID
}

// Strike makes a guess in a duel. On an open duel, the first striker
// becomes the challenger.
func Strike(cur realm, id uint64, word string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	d := mustDuel(id)
	mustLive(d)
	if caller == d.Setter {
		panic("you cannot strike your own seal")
	}
	if d.Challenger == "" {
		d.Challenger = caller
		getPlayer(caller).DuelsPlayed++
	} else if caller != d.Challenger {
		panic("only the challenger can strike this seal")
	} else if len(d.Guesses) == 0 {
		getPlayer(caller).DuelsPlayed++
	}
	if d.Pending() {
		panic("wait for the setter to mark your last guess")
	}
	if d.Over() {
		panic("this duel is over; waiting for the setter to unseal")
	}
	w := mustWord(word)
	d.Guesses = append(d.Guesses, w)
	d.Marks = append(d.Marks, "")
	d.LastMove = time.Now().Unix()
	chain.Emit("Strike", "duel", u64(id), "by", caller.String(), "round", itoa(len(d.Guesses)))
}

// Mark answers the challenger's latest guess. marks is five symbols:
// g (right spot), y (elsewhere), x (absent). Every mark is audited against
// the sealed word when you unseal, so lying cannot win.
func Mark(cur realm, id uint64, marks string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	d := mustDuel(id)
	mustLive(d)
	if caller != d.Setter {
		panic("only the setter can mark guesses")
	}
	if !d.Pending() {
		panic("there is no guess waiting for a mark")
	}
	must(wp.ValidMarks(marks))
	d.Marks[len(d.Marks)-1] = marks
	d.LastMove = time.Now().Unix()
	chain.Emit("Mark", "duel", u64(id), "round", itoa(len(d.Marks)), "marks", marks)
}

// Unseal reveals the word and salt. The realm checks them against the
// commitment, scores any guess still waiting, replays every mark the setter
// gave, and settles the duel.
func Unseal(cur realm, id uint64, word, salt string) string {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	d := mustDuel(id)
	mustLive(d)
	if caller != d.Setter {
		panic("only the setter can unseal")
	}
	w, err := wp.Normalize(word)
	must(err)
	must(wp.ValidSalt(salt))
	if !wp.Opens(d.Commitment, w, salt) {
		panic("word and salt do not match the seal")
	}
	d.Word = w

	lie := wp.Audit(w, d.Guesses, d.Marks)
	notWord := !fivewords.Guesses.Has(w)
	idleChallenger := !d.Pending() && !d.Over() && time.Now().Unix()-d.LastMove >= DuelTimeout
	// score whatever is still waiting, so the board shows the truth
	for i := range d.Guesses {
		if d.Marks[i] == "" {
			d.Marks[i] = wp.Score(d.Guesses[i], w)
		}
	}
	switch {
	case len(d.Guesses) == 0:
		d.Outcome = OutCancelled
	case lie >= 0 || notWord:
		d.Outcome = OutLiar
		d.LieRound = lie + 1
		if notWord {
			d.LieRound = 0
		}
		getPlayer(d.Setter).Lies++
	case wp.IsSolved(d.Marks[len(d.Marks)-1]):
		d.Outcome = OutSolved
	case len(d.Guesses) == wp.MaxGuesses:
		d.Outcome = OutStumped
	case idleChallenger:
		d.Outcome = OutAbandoned
	default:
		d.Outcome = OutConceded
	}
	settle(d)
	return d.Outcome
}

// Claim lets the challenger win a duel whose setter has been silent for
// 24 hours while it was their move (marking a guess, or unsealing).
func Claim(cur realm, id uint64) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	d := mustDuel(id)
	mustLive(d)
	if caller != d.Challenger {
		panic("only the challenger can claim")
	}
	if !d.Pending() && !d.Over() {
		panic("it is your move, not the setter's")
	}
	if wait := DuelTimeout - (time.Now().Unix() - d.LastMove); wait > 0 {
		panic("the setter still has " + strconv.FormatInt((wait+59)/60, 10) + " minutes to answer")
	}
	d.Outcome = OutForfeit
	getPlayer(d.Setter).Forfeits++
	settle(d)
}

func settle(d *Duel) {
	d.Settled = runtime.ChainHeight()
	switch d.Winner() {
	case d.Challenger:
		getPlayer(d.Challenger).DuelWins++
		getPlayer(d.Setter).DuelLosses++
	case d.Setter:
		getPlayer(d.Setter).DuelWins++
		getPlayer(d.Challenger).DuelLosses++
	}
	chain.Emit("Settle", "duel", u64(d.ID), "outcome", d.Outcome)
}

// Pending reports whether the latest guess waits for the setter's mark.
func (d *Duel) Pending() bool { return len(d.Marks) > 0 && d.Marks[len(d.Marks)-1] == "" }

// Over reports whether play has ended (solved claim or six marked guesses).
func (d *Duel) Over() bool {
	n := len(d.Marks)
	if n == 0 || d.Marks[n-1] == "" {
		return false
	}
	return wp.IsSolved(d.Marks[n-1]) || n == wp.MaxGuesses
}

// Winner returns the winner of a settled duel, or "" (open, cancelled).
func (d *Duel) Winner() address {
	switch d.Outcome {
	case OutSolved, OutLiar, OutForfeit, OutConceded:
		return d.Challenger
	case OutStumped, OutAbandoned:
		return d.Setter
	}
	return ""
}

// DuelCount returns how many duels were sealed.
func DuelCount() int { return duels.Size() }

func mustDuel(id uint64) *Duel {
	v := duels.Get(duelKey(id))
	if v == nil {
		panic("duel #" + u64(id) + " not found")
	}
	return v.(*Duel)
}

func mustLive(d *Duel) {
	if d.Outcome != "" {
		panic("duel #" + u64(d.ID) + " is settled (" + d.Outcome + ")")
	}
}

func duelKey(id uint64) string {
	s := u64(id)
	return "00000000"[:8-len(s)] + s
}

func u64(n uint64) string { return strconv.FormatUint(n, 10) }
