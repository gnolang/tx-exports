package orgen

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	dice "gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/dice/v0"
	"gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/roundvote/v0"
	"gno.land/p/nt/avl/v0"
)

type heroState struct {
	Name      string
	HP        int
	Gold      int
	Depth     int
	Items     []int // item numbers, oldest first
	Run       int
	BornRound int
	Rounds    int
	Look      int // portrait palette, rolled at birth
}

type runState struct {
	ID          int
	Hero        string
	Look        int
	BornRound   int
	DiedRound   int
	Rounds      int
	MaxDepth    int
	Gold        int
	Alive       bool
	Cause       string // title of the encounter that killed the hero
	CauseText   string
	CauseForger address
	DiedAt      int64
	voters      *avl.Tree // address -> votes cast in this run
}

type handState struct {
	Addr       address
	Votes      int
	Runs       int
	LastRun    int
	Deepest    int
	Streak     int
	BestStreak int
	LastDay    int64
	FirstDay   int64
	Forged     int
	ForgeWins  int
	LastForge  int64 // day of last forge, +1 so zero means never
	ForgeVotes int
	CalledIt   int // rounds where this hand's road would have worked and the House's failed
}

// Entry is one line of the chronicle: everything needed to retell and
// re-check a round.
type Entry struct {
	Round     int
	Run       int
	Encounter int
	Choice    int // -1: nobody voted, the hero rested
	Counts    []int
	Hands     int
	SeedInput string
	Seed      string // hex of sha256(SeedInput)
	TieFace   int    // 0 if no tie
	TieSides  int
	Notation  string
	Faces     []int
	Bonus     int // from items
	Luck      int // from the omen
	Total     int
	DC        int
	Success   bool
	Outcome   string
	HP        int
	Gold      int
	Depth     int
	Gained    int // item number gained, 0 if none
	Lost      int // item number lost, 0 if none
	Died      bool
	Time      int64
	Height    int64
	NextHero  string // set when a new hero was born this round
	Roads     []Road // every choice under the same throw, the road taken included
	CalledIt  int    // hands whose road would have worked when the House's failed
}

// Road is what one choice would have done with this round's dice. Every
// choice is checked against the same throw, so the roads not taken are as
// verifiable as the one taken.
type Road struct {
	Checked bool // false: the choice needs no roll and always works
	Faces   []int
	Total   int
	DC      int
	Success bool
}

// seedFor builds the seed input string and its sha256.
func seedFor(parts ...string) []byte {
	return dice.Seed(append([]string{"orgen"}, parts...)...)
}

// catchUp brings the world up to date: at most one day roll-over and at
// most one round resolution per call, so gas stays bounded however long the
// house sat empty.
func catchUp(now int64) {
	rollDay(now)
	if round.Expired(now) {
		resolve(now)
	}
}

// resolve closes the current round, rolls, applies the outcome, records it
// and opens the next round.
func resolve(now int64) {
	enc := mustEncounter(roundEnc)
	height := runtime.ChainHeight()
	counts := round.Counts()
	countStr := make([]string, len(counts))
	for i, c := range counts {
		countStr[i] = strconv.Itoa(c)
	}
	input := strings.Join([]string{
		"orgen",
		"run:" + strconv.Itoa(runID),
		"round:" + strconv.Itoa(roundID),
		"counts:" + strings.Join(countStr, ","),
		"ballots:" + round.Digest(),
		"height:" + strconv.FormatInt(height, 10),
	}, "|")
	seed := dice.Seed(input)

	e := &Entry{
		Round:     roundID,
		Run:       runID,
		Encounter: enc.ID,
		Choice:    -1,
		Counts:    counts,
		Hands:     round.Total(),
		SeedInput: input,
		Seed:      dice.Hex(seed),
		Time:      now,
		Height:    height,
	}

	leaders := round.Leaders()
	if len(leaders) == 0 {
		mustClose(now, 0)
		hero.HP = clamp(hero.HP+1, 0, MaxHP)
		e.Success = true
		e.Outcome = "The Lantern House was quiet. " + hero.Name + " rested by the fire."
	} else {
		pick := 0
		if len(leaders) > 1 {
			e.TieSides = len(leaders)
			e.TieFace = dice.Die(dice.Sub(seed, "tie"), 0, len(leaders))
			pick = e.TieFace - 1
		}
		mustClose(now, pick)
		roundsWithVotes++
		e.Choice = round.Winner()
		ch := enc.Choices[e.Choice]
		e.Roads = roadsFor(enc, dice.Sub(seed, "check"))
		road := e.Roads[e.Choice]
		e.Success = road.Success
		if road.Checked {
			res, _ := dice.Roll(dice.Sub(seed, "check"), ch.Dice)
			e.Notation = res.Spec.String()
			e.Faces = road.Faces
			e.Bonus = itemBonus(ch.Kind)
			e.Luck = omen
			e.Total = road.Total
			e.DC = ch.DC
			if !e.Success {
				e.CalledIt = creditCallers(e.Choice, e.Roads)
			}
		}
		eff, text := ch.Win, ch.WinText
		if !e.Success {
			eff, text = ch.Lose, ch.LoseText
		}
		e.Gained, e.Lost = applyEffect(eff)
		e.Outcome = text
	}

	hero.Rounds++
	r := currentRun()
	r.Rounds = hero.Rounds
	r.Gold = hero.Gold
	if hero.Depth > r.MaxDepth {
		r.MaxDepth = hero.Depth
	}
	if hero.Depth > deepestDepth {
		deepestDepth = hero.Depth
		deepestHero = hero.Name
	}
	e.HP, e.Gold, e.Depth = hero.HP, hero.Gold, hero.Depth

	chain.Emit("RoundResolved",
		"round", strconv.Itoa(roundID),
		"choice", strconv.Itoa(e.Choice),
		"seed", e.Seed,
		"total", strconv.Itoa(e.Total),
		"dc", strconv.Itoa(e.DC),
		"success", strconv.FormatBool(e.Success),
	)

	if hero.HP <= 0 {
		e.Died = true
		r.Alive = false
		r.DiedRound = roundID
		r.Cause = enc.Title
		r.CauseText = e.Outcome
		r.CauseForger = enc.Forger
		r.DiedAt = now
		chain.Emit("HeroDied",
			"run", strconv.Itoa(runID),
			"hero", r.Hero,
			"depth", strconv.Itoa(r.MaxDepth),
			"rounds", strconv.Itoa(r.Rounds),
			"hands", strconv.Itoa(r.voters.Size()),
		)
		birth(dice.Sub(seed, "birth"), roundID+1)
		e.NextHero = hero.Name
	}

	chronicle.Set(pad(roundID), e)
	openRound(now, seed)
}

// roadsFor checks every choice of enc against the same throw. It runs
// before the outcome is applied, so item bonuses are the ones the hero
// carried into the round.
func roadsFor(enc *Encounter, check []byte) []Road {
	roads := make([]Road, len(enc.Choices))
	for i, c := range enc.Choices {
		if c.Dice == "" {
			roads[i] = Road{Success: true}
			continue
		}
		res, err := dice.Roll(check, c.Dice)
		if err != nil {
			panic("orgen: bad dice in encounter " + strconv.Itoa(enc.ID))
		}
		total := res.Total + itemBonus(c.Kind) + omen
		roads[i] = Road{Checked: true, Faces: res.Faces, Total: total, DC: c.DC, Success: total >= c.DC}
	}
	return roads
}

// creditCallers gives a point of foresight to every hand that voted for a
// checked road that would have worked, in a round where the House's choice
// failed. It reads at most maxCallers ballots, so gas stays bounded.
func creditCallers(taken int, roads []Road) int {
	n := 0
	for _, bl := range round.Ballots(0, maxCallers) {
		r := roads[bl.Choice]
		if bl.Choice == taken || !r.Checked || !r.Success {
			continue
		}
		if h := getHand(bl.Voter); h != nil {
			h.CalledIt++
			n++
		}
	}
	return n
}

func mustClose(now int64, pick int) {
	if err := round.Close(now, pick); err != nil {
		panic("orgen: " + err.Error())
	}
}

// birth rolls a new hero and starts a new run.
func birth(seed []byte, bornRound int) {
	runID++
	name := heroNames[dice.Die(dice.Sub(seed, "name"), 0, len(heroNames))-1] + " " +
		heroEpithets[dice.Die(dice.Sub(seed, "epithet"), 0, len(heroEpithets))-1]
	look := dice.Die(dice.Sub(seed, "look"), 0, len(palettes)) - 1
	hero = &heroState{
		Name:      name,
		HP:        MaxHP,
		Gold:      5,
		Items:     []int{},
		Run:       runID,
		BornRound: bornRound,
		Look:      look,
	}
	runs.Set(pad(runID), &runState{
		ID:        runID,
		Hero:      name,
		Look:      look,
		BornRound: bornRound,
		Alive:     true,
		voters:    avl.NewTree(),
	})
	chain.Emit("RunStarted", "run", strconv.Itoa(runID), "hero", name)
}

// openRound draws the next encounter for the hero's depth and opens voting.
func openRound(now int64, seed []byte) {
	roundID++
	deck := bandDeck[bandOf(hero.Depth)]
	if len(deck) == 0 {
		deck = bandDeck[BandShallow]
	}
	i := dice.Die(dice.Sub(seed, "draw"), 0, len(deck)) - 1
	if deck[i] == roundEnc && len(deck) > 1 {
		i = (i + 1) % len(deck) // never the same encounter twice in a row
	}
	roundEnc = deck[i]
	enc := mustEncounter(roundEnc)
	// The clock starts at the first vote (see startClock), so an empty round
	// waits for players instead of expiring unseen.
	r, err := roundvote.New(len(enc.Choices), now, now+idleWindow)
	if err != nil {
		panic("orgen: " + err.Error())
	}
	round = r
	rounds.Set(pad(roundID), r)
}

// startClock gives an empty round its real deadline, from now. Called just
// before the round's first vote.
func startClock(now int64) {
	if round.Total() > 0 {
		return
	}
	round = roundvote.MustNew(round.Choices(), now, now+roundLength)
	rounds.Set(pad(roundID), round)
}

// clockStarted reports whether the current round has had its first vote.
func clockStarted() bool { return round.Total() > 0 }

// applyEffect changes the hero and returns the item gained and lost.
func applyEffect(e Effect) (gained, lost int) {
	hero.HP = clamp(hero.HP+e.HP, 0, MaxHP)
	hero.Gold = clamp(hero.Gold+e.Gold, 0, 1000000)
	hero.Depth = clamp(hero.Depth+e.Depth, 0, 1000)
	if e.LoseItem && len(hero.Items) > 0 {
		lost = hero.Items[len(hero.Items)-1]
		hero.Items = hero.Items[:len(hero.Items)-1]
	}
	if e.Item > 0 && e.Item <= len(items) {
		if len(hero.Items) >= MaxItems {
			lost = hero.Items[0]
			hero.Items = hero.Items[1:]
		}
		hero.Items = append(hero.Items, e.Item)
		gained = e.Item
	}
	return gained, lost
}

// itemBonus is +1 per carried item of the given kind, up to MaxItemBonus.
func itemBonus(k Kind) int {
	if k == KindLuck {
		return 0
	}
	n := 0
	for _, it := range hero.Items {
		if items[it-1].Kind == k {
			n++
		}
	}
	if n > MaxItemBonus {
		n = MaxItemBonus
	}
	return n
}

func clamp(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// ── The Omen ─────────────────────────────────────────────────────────────
// Today's luck comes from yesterday's loyalty: the share of the day-before's
// hands who came back yesterday. Every action is O(1).

// OmenDay is one day's record.
type OmenDay struct {
	Day       int64
	Hands     int // unique hands that day
	Returning int // of them, how many also played the day before
	PrevHands int // unique hands the day before
	Next      int // the omen this day earned for the next day
}

var (
	curDay       int64
	dayHands     int
	dayReturning int
	prevDayHands int
	omen         int             // luck applied to every roll today: -1, 0 or +1
	omenDays     = avl.NewTree() // pad(day) -> *OmenDay
)

// omenFor turns a day's numbers into tomorrow's luck.
func omenFor(returning, prevHands int) int {
	if prevHands < OmenMinHands {
		return 0
	}
	pct := returning * 100 / prevHands
	switch {
	case pct >= OmenGoodPercent:
		return 1
	case pct < OmenIllPercent:
		return -1
	default:
		return 0
	}
}

// rollDay moves the omen and the forge to a new day if one has started.
func rollDay(now int64) {
	today := now / secondsPerDay
	if today <= curDay {
		return
	}
	next := omenFor(dayReturning, prevDayHands)
	omenDays.Set(pad(int(curDay)), &OmenDay{
		Day:       curDay,
		Hands:     dayHands,
		Returning: dayReturning,
		PrevHands: prevDayHands,
		Next:      next,
	})
	if today == curDay+1 {
		omen = next
		prevDayHands = dayHands
	} else {
		// A whole day passed with nobody: no omen, and nobody to return.
		omen = 0
		prevDayHands = 0
	}
	curDay = today
	dayHands = 0
	dayReturning = 0
	chain.Emit("OmenSet", "day", strconv.FormatInt(today, 10), "luck", strconv.Itoa(omen))
	rollForge(now, today)
}

// touch records that addr acted today and returns its hand.
func touch(addr address) *handState {
	h := getHand(addr)
	if h == nil {
		h = &handState{Addr: addr, FirstDay: curDay, LastDay: -10}
		hands.Set(addr.String(), h)
	}
	if h.LastDay != curDay {
		dayHands++
		if h.LastDay == curDay-1 {
			dayReturning++
			h.Streak++
		} else {
			h.Streak = 1
		}
		if h.Streak > h.BestStreak {
			h.BestStreak = h.Streak
		}
		h.LastDay = curDay
	}
	return h
}
