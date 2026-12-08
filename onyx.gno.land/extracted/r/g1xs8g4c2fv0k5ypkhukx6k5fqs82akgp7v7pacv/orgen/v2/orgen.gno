// Package orgen is one hero played by everyone on Gno.land.
//
// Every round the Lantern House votes on the hero's next move, one vote per
// address. When the round's time is up, the next call rolls dice anyone can
// re-check, the hero lives with the result, and a new round opens. When the
// hero dies the run goes into the Hall of the Fallen with every hand that
// played it.
//
// Players forge new encounters from fixed parts (no free text), and the
// house's loyalty becomes the hero's luck: the Omen.
package orgen

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/roundvote/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

// ownerAddr deploys and administers the realm. The deploy script replaces
// this development address with the real one.
const ownerAddr address = "g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv"

// The realm's own path, for links and for agents.
const (
	pkgPath = "gno.land/r/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/orgen/v2"
	webPath = "/r/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/orgen/v2"
	webHost = "https://onyx.testnets.gno.land" // for links shared outside gnoweb
)

// Game rules.
const (
	MaxHP              = 20
	MaxItems           = 6
	MaxItemBonus       = 3
	DefaultRoundLength = int64(3600) // seconds
	MinRoundLength     = int64(60)
	MaxRoundLength     = int64(86400)
	ForgeCapPerDay     = 20
	OmenMinHands       = 3  // fewer hands than this yesterday: no omen
	OmenGoodPercent    = 50 // returning share for a good omen
	OmenIllPercent     = 20 // below this share: ill omen
	secondsPerDay      = int64(86400)
	maxCallers         = 200 // ballots read when crediting foresight
	// QuorumCap is the largest round whose voters the next round waits
	// for. After a bigger round, the next one runs on its clock alone.
	QuorumCap = 50
	// QuorumRounds is how many past rounds the quorum looks back over: a
	// hand that voted in any of them is waited for.
	QuorumRounds = 2
	// QuorumGrace is how long a new round stays open before it can roll
	// early, so a newcomer always has a moment to get a vote in. A lone
	// player's rounds don't wait for it.
	QuorumGrace = int64(15)
	// idleWindow is how long an empty round stays open. The real clock
	// starts at the first vote.
	idleWindow = int64(100 * 365 * 86400)
)

// Error messages. Realms panic on bad input; these strings are what the
// caller sees.
const (
	errPaused      = "orgen: the Lantern House is closed for a moment (paused by the keeper)"
	errNotUserCall = "orgen: only a direct call from a wallet counts (no scripts, no contracts)"
	errSpoofed     = "orgen: spoofed realm"
	errNotOwner    = "orgen: only the keeper can do that"
)

var (
	owner  = ownable.NewWithAddress(ownerAddr)
	paused bool

	roundLength = DefaultRoundLength

	// The hero and their runs.
	hero  *heroState
	runID int
	runs  = avl.NewTree() // pad(runID) -> *runState

	// The current round.
	roundID  int
	round    *roundvote.Round
	roundEnc int             // encounter id
	rounds   = avl.NewTree() // pad(roundID) -> *roundvote.Round, kept so past ballots stay readable

	// The quorum: the hands that voted in the last QuorumRounds rounds.
	// Once all of them have voted in this one, the round rolls at once
	// instead of waiting for its clock.
	recentVoters = avl.NewTree() // address -> last round it voted in (int)
	quorumIn     int             // how many of recentVoters have voted this round
	quorumOff    bool            // too many recent hands: rounds use the clock
	roundOpened  int64           // when the current round opened
	recentEnc    []int           // the last few encounters, not drawn again soon

	// The story so far: pad(roundID) -> *Entry.
	chronicle = avl.NewTree()

	// The deck: pad(encounterID) -> *Encounter, and ids per band.
	encounters = avl.NewTree()
	encSeq     int
	bandDeck   = [][]int{{}, {}, {}}

	// Every address that ever played: address -> *handState.
	hands = avl.NewTree()

	// Lifetime counters for :stats.
	totalVotes     int
	deepestDepth   int
	deepestHero    string
	forgedMet      int // forged encounters the hero has met
	forgeProposals int
)

func init() {
	setup(time.Now().Unix())
}

// setup loads the base deck, rolls the first hero and opens round 1.
func setup(now int64) {
	for _, e := range baseEncounters() {
		addEncounter(e)
	}
	curDay = now / secondsPerDay
	seed := seedFor("genesis", strconv.FormatInt(now, 10))
	birth(seed, 0)
	openRound(now, seed)
}

// ── Player actions ───────────────────────────────────────────────────────

// Vote casts the caller's vote for choice (0-based) in the given round.
// One vote per address per round. A round's clock starts at its first vote.
// The round rolls in this same call once every hand from the last few
// rounds has voted (see quorumReady), so a lone player sees the dice at once.
// If the round's time is up, this call rolls its dice first; the late vote
// is not counted, but the roll it triggered stands.
func Vote(cur realm, roundNumber int, choice int) {
	caller := guardPlayer(cur)
	now := time.Now().Unix()
	before := roundID
	catchUp(now)
	if roundNumber != roundID {
		if roundID != before && roundNumber == before {
			// This call rolled the round the caller meant to vote in. Keep
			// the roll (a panic would undo it) and tell the caller.
			if old, ok := rounds.Get(pad(before)).(*roundvote.Round); ok {
				if _, voted := old.Ballot(caller); !voted {
					touch(caller).LateRound = before
				}
			}
			chain.Emit("LateVote", "round", strconv.Itoa(before), "voter", caller.String())
			return
		}
		if roundNumber < roundID {
			panic("orgen: round " + strconv.Itoa(roundNumber) + " has already rolled; reload the page and vote in round " + strconv.Itoa(roundID))
		}
		panic("orgen: round " + strconv.Itoa(roundNumber) + " hasn't opened yet; the current round is " + strconv.Itoa(roundID))
	}
	if !round.Open(now) {
		panic("orgen: round " + strconv.Itoa(roundID) + " has ended; roll the dice with Advance first")
	}
	enc := mustEncounter(roundEnc)
	if choice < 0 || choice >= len(enc.Choices) {
		panic("orgen: choice must be between 0 and " + strconv.Itoa(len(enc.Choices)-1))
	}
	startClock(now)
	if err := round.Vote(caller, choice, now); err != nil {
		if err == roundvote.ErrAlreadyVoted {
			panic("orgen: you already voted this round")
		}
		panic("orgen: " + err.Error())
	}
	h := touch(caller)
	h.Votes++
	if hero.Depth > h.Deepest {
		h.Deepest = hero.Depth
	}
	if h.LastRun != runID {
		h.LastRun = runID
		h.Runs++
	}
	r := currentRun()
	n, _ := r.voters.Get(caller.String()).(int)
	r.voters.Set(caller.String(), n+1)
	totalVotes++
	if recentVoters.Has(caller.String()) {
		quorumIn++
	}

	chain.Emit("Voted",
		"round", strconv.Itoa(roundID),
		"choice", strconv.Itoa(choice),
		"voter", caller.String(),
	)
	if quorumReady(now) {
		resolve(now)
	}
}

// Advance resolves the current round if its time is up, or if everyone it
// waits for has voted and its grace period has passed, and rolls the day
// over if a new day has started. Anyone may call it; it does nothing when
// there is nothing to do.
func Advance(cur realm) {
	guardPlayer(cur)
	now := time.Now().Unix()
	catchUp(now)
	if quorumReady(now) {
		resolve(now)
	} else if quorumMet() {
		panic("orgen: everyone is in, but a new round stays open " + strconv.FormatInt(QuorumGrace, 10) +
			" seconds for newcomers; roll the dice from " + clockSec(roundOpened+QuorumGrace))
	}
}

// ── Keeper (owner) actions ───────────────────────────────────────────────
// The keeper can tune pacing and add content. The keeper cannot vote twice,
// change votes or rolls, or rewrite the chronicle.

// SetRoundLength sets how long rounds last, in seconds (60 to 86400). If
// nobody has voted in the current round yet, it takes the new length now.
// Judge mode uses short rounds so judges can watch rounds resolve.
func SetRoundLength(cur realm, seconds int64) {
	guardOwner(cur)
	if seconds < MinRoundLength || seconds > MaxRoundLength {
		panic("orgen: round length must be between 60 and 86400 seconds")
	}
	// An empty round has no clock yet and picks up the new length at its
	// first vote. A round with votes keeps its deadline: nobody's vote is
	// moved.
	roundLength = seconds
	chain.Emit("RoundLengthSet", "seconds", strconv.FormatInt(seconds, 10))
}

// SetPaused stops (true) or resumes (false) all player actions.
func SetPaused(cur realm, p bool) {
	guardOwner(cur)
	paused = p
	chain.Emit("Paused", "paused", strconv.FormatBool(p))
}

// AddEncounter adds an official encounter to the deck from forge parts,
// without a vote. It is how content packs ship without a redeploy.
func AddEncounter(cur realm, foe, band, reward, risk int) {
	guardOwner(cur)
	validateParts(foe, band, reward, risk)
	e := buildForged(foe, band, reward, risk, "", 0)
	id := addEncounter(e)
	chain.Emit("EncounterAdded", "id", strconv.Itoa(id))
}

// TransferOwnership hands the keeper role to another address.
func TransferOwnership(cur realm, newOwner address) {
	guardOwner(cur)
	if err := owner.TransferOwnership(0, cur, newOwner); err != nil {
		panic("orgen: " + err.Error())
	}
}

// ── Guards ───────────────────────────────────────────────────────────────

// guardPlayer requires a direct wallet call. A script (maketx run) or a
// contract could otherwise resolve a round, look at the result and revert
// the whole transaction until the dice suit it.
func guardPlayer(cur realm) address {
	if !cur.IsCurrent() {
		panic(errSpoofed)
	}
	if paused {
		panic(errPaused)
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(errNotUserCall)
	}
	return prev.Address()
}

func guardOwner(cur realm) {
	if !cur.IsCurrent() {
		panic(errSpoofed)
	}
	if !owner.OwnedBy(cur.Previous().Address()) {
		panic(errNotOwner)
	}
}

// ── Small helpers ────────────────────────────────────────────────────────

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func addEncounter(e Encounter) int {
	encSeq++
	e.ID = encSeq
	enc := e
	encounters.Set(pad(e.ID), &enc)
	bandDeck[e.Band] = append(bandDeck[e.Band], e.ID)
	return e.ID
}

func mustEncounter(id int) *Encounter {
	v := encounters.Get(pad(id))
	if v == nil {
		panic("orgen: unknown encounter " + strconv.Itoa(id))
	}
	return v.(*Encounter)
}

func currentRun() *runState {
	return runs.Get(pad(runID)).(*runState)
}

func getRun(id int) *runState {
	v := runs.Get(pad(id))
	if v == nil {
		return nil
	}
	return v.(*runState)
}

func getHand(addr address) *handState {
	v := hands.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*handState)
}
