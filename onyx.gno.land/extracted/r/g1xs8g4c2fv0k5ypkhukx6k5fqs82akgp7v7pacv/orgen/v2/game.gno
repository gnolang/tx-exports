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
	Look      int    // portrait palette, rolled at birth
	HeirOf    string // the fallen hero who left this one an item, if any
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
	Heirloom    int // the item this hero left to the next one, 0 if none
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
	ForgeMet   int   // forged encounters of this hand that the hero has met
	LastForge  int64 // day of last forge, +1 so zero means never
	CalledIt   int   // rounds where this hand's road would have worked and the House's failed
	LateRound  int   // the last round this hand voted in too late, 0 if none
}

// Entry is one line of the chronicle: everything needed to retell and
// re-check a round.
type Entry struct {
	Round       int
	Run         int
	Encounter   int
	Choice      int // the House's choice, 0-based
	Counts      []int
	Hands       int
	SeedInput   string
	Seed        string // hex of sha256(SeedInput)
	TieFace     int    // 0 if no tie
	TieSides    int
	Notation    string
	Faces       []int
	Bonus       int // from items
	Luck        int // from the omen
	Total       int
	DC          int
	Success     bool
	Outcome     string
	HP          int
	Gold        int
	Depth       int
	Gained      int // item number gained, 0 if none
	Lost        int // item number lost, 0 if none
	Died        bool
	Time        int64
	Height      int64
	NextHero    string // set when a new hero was born this round
	Bonuses     int    // item bonus per kind when rolled: fight + 4×sneak + 16×wits
	CalledIt    int    // hands whose road would have worked when the House's failed
	Early       bool   // rolled before the clock ran out, because the quorum voted
	GoldBefore  int    // the hero's gold when the dice rolled
	ItemsBefore int    // how many items the hero carried when the dice rolled
}

// Road is what one choice would have done with this round's dice. Every
// choice is checked against the same throw, so the roads not taken are as
// verifiable as the one taken. Roads are not stored: Entry.Roads rebuilds
// them from the seed, which keeps each round's storage small.
type Road struct {
	Checked bool // false: the choice needs no roll and works if the hero can pay
	Short   bool // the hero couldn't pay for this choice: nothing happens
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

	// A round only closes after its first vote has started its clock, so
	// there is always at least one leader.
	leaders := round.Leaders()
	e.Early = now < round.Deadline()
	pick := 0
	if len(leaders) > 1 {
		e.TieSides = len(leaders)
		e.TieFace = dice.Die(dice.Sub(seed, "tie"), 0, len(leaders))
		pick = e.TieFace - 1
	}
	mustClose(now, pick)
	e.Choice = round.Winner()
	ch := enc.Choices[e.Choice]
	e.Bonuses = packBonuses()
	e.Luck = omen
	e.GoldBefore, e.ItemsBefore = hero.Gold, len(hero.Items)
	roads := roadsFor(enc, dice.Sub(seed, "check"), e.Bonuses, e.Luck, e.GoldBefore, e.ItemsBefore)
	road := roads[e.Choice]
	e.Success = road.Success
	if road.Checked {
		res, _ := dice.Roll(dice.Sub(seed, "check"), ch.Dice)
		e.Notation = res.Spec.String()
		e.Faces = road.Faces
		e.Bonus = itemBonus(ch.Kind)
		e.Total = road.Total
		e.DC = ch.DC
	}
	if !e.Success {
		e.CalledIt = creditCallers(e.Choice, roads)
	}
	eff, text := ch.Win, ch.WinText
	if road.Short {
		eff, text = Effect{}, shortText(ch, e.GoldBefore)
	} else if !e.Success {
		eff, text = ch.Lose, ch.LoseText
	}
	e.Gained, e.Lost = applyEffect(eff)
	e.Outcome = text
	rememberVoters()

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
		// The fallen hero's newest item goes to the next one.
		if n := len(hero.Items); n > 0 {
			r.Heirloom = hero.Items[n-1]
		}
		birth(dice.Sub(seed, "birth"), roundID+1)
		if r.Heirloom > 0 {
			hero.Items = []int{r.Heirloom}
			hero.HeirOf = r.Hero
		}
		e.NextHero = hero.Name
	}

	chronicle.Set(pad(roundID), e)
	openRound(now, seed)
}

// roadsFor checks every choice of enc against the same throw, with the
// item bonuses (packed as in Entry.Bonuses), the omen, and the gold and
// item count the hero had at the time.
func roadsFor(enc *Encounter, check []byte, bonuses, luck, gold, kit int) []Road {
	roads := make([]Road, len(enc.Choices))
	for i, c := range enc.Choices {
		if c.Dice == "" {
			short := !canPay(c, gold, kit)
			roads[i] = Road{Success: !short, Short: short}
			continue
		}
		res, err := dice.Roll(check, c.Dice)
		if err != nil {
			panic("orgen: bad dice in encounter " + strconv.Itoa(enc.ID))
		}
		total := res.Total + unpackBonus(bonuses, c.Kind) + luck
		roads[i] = Road{Checked: true, Faces: res.Faces, Total: total, DC: c.DC, Success: total >= c.DC}
	}
	return roads
}

// Roads rebuilds what every choice would have done in this round.
func (e *Entry) Roads() []Road {
	return roadsFor(mustEncounter(e.Encounter), dice.Sub(dice.Seed(e.SeedInput), "check"),
		e.Bonuses, e.Luck, e.GoldBefore, e.ItemsBefore)
}

// chancePercent is the chance, in whole percent, that notation plus mod
// reaches dc. It counts every face combination, so it is exact.
func chancePercent(notation string, mod, dc int) int {
	spec, err := dice.Parse(notation)
	if err != nil || spec.Count > 4 || spec.Sides > 20 {
		return 0
	}
	ways := []int{1} // ways[s] = combinations summing to s
	for d := 0; d < spec.Count; d++ {
		next := make([]int, len(ways)+spec.Sides)
		for s, w := range ways {
			for f := 1; f <= spec.Sides; f++ {
				next[s+f] += w
			}
		}
		ways = next
	}
	hit, all := 0, 0
	for s, w := range ways {
		all += w
		if s+spec.Modifier+mod >= dc {
			hit += w
		}
	}
	return (hit*100 + all/2) / all
}

// canPay reports whether a no-roll choice's price is covered: its gold
// cost, or an item to give up.
func canPay(c Choice, gold, kit int) bool {
	if c.Dice != "" {
		return true
	}
	if c.Win.Gold < 0 && gold < -c.Win.Gold {
		return false
	}
	return !c.Win.LoseItem || kit > 0
}

// shortText tells what happens when the House picks a price the hero
// can't pay.
func shortText(c Choice, gold int) string {
	if c.Win.Gold < 0 && gold < -c.Win.Gold {
		return "The hero has " + strconv.Itoa(gold) + " gold, not " + strconv.Itoa(-c.Win.Gold) + ". Nothing happens."
	}
	return "The hero has nothing to give. Nothing happens."
}

// packBonuses stores the hero's item bonus for each kind in one int.
func packBonuses() int {
	return itemBonus(KindFight) + 4*itemBonus(KindSneak) + 16*itemBonus(KindWits)
}

func unpackBonus(packed int, k Kind) int {
	switch k {
	case KindFight:
		return packed % 4
	case KindSneak:
		return packed / 4 % 4
	case KindWits:
		return packed / 16 % 4
	}
	return 0
}

// creditCallers gives a point of foresight to every hand that voted for a
// road that would have worked, in a round where the House's choice failed. It reads at most maxCallers ballots, so gas stays bounded.
func creditCallers(taken int, roads []Road) int {
	n := 0
	for _, bl := range round.Ballots(0, maxCallers) {
		r := roads[bl.Choice]
		if bl.Choice == taken || !r.Success {
			continue
		}
		if h := getHand(bl.Voter); h != nil {
			h.CalledIt++
			n++
		}
	}
	return n
}

// mustClose closes the current round. A round that ends early, because
// its quorum voted, is closed at its own deadline: roundvote only compares
// numbers, and the deadline is the earliest time it accepts.
func mustClose(now int64, pick int) {
	at := now
	if at < round.Deadline() {
		at = round.Deadline()
	}
	if err := round.Close(at, pick); err != nil {
		panic("orgen: " + err.Error())
	}
}

// quorumMet reports whether every hand that voted in the last
// QuorumRounds rounds has voted in this one. The very first round has
// nobody to wait for. With more than QuorumCap recent hands, rounds wait
// for their clock.
func quorumMet() bool {
	if quorumOff || round.Total() == 0 {
		return false
	}
	return quorumIn >= recentVoters.Size()
}

// quorumReady reports whether the current round can roll before its clock
// runs out: its quorum has voted and it has been open for QuorumGrace. A
// quorum of one (a lone player) doesn't wait for the grace period.
func quorumReady(now int64) bool {
	return quorumMet() && (recentVoters.Size() <= 1 || now >= roundOpened+QuorumGrace)
}

// rememberVoters adds the closing round's voters to the quorum and drops
// hands that haven't voted in the last QuorumRounds rounds. It reads at
// most QuorumCap+1 ballots and the tree holds at most QuorumRounds rounds
// of them, so its gas is bounded.
func rememberVoters() {
	quorumIn = 0
	bs := round.Ballots(0, QuorumCap+1)
	if len(bs) > QuorumCap {
		recentVoters = avl.NewTree()
		quorumOff = true
		return
	}
	for _, b := range bs {
		recentVoters.Set(b.Voter.String(), roundID)
	}
	var stale []string
	recentVoters.Iterate("", "", func(k string, v any) bool {
		if v.(int) <= roundID-QuorumRounds {
			stale = append(stale, k)
		}
		return false
	})
	for _, k := range stale {
		recentVoters.Remove(k)
	}
	quorumOff = recentVoters.Size() > QuorumCap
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
	if id, ok := nextForged(bandOf(hero.Depth)); ok {
		// A player forged this one: it goes first.
		roundEnc = id
	} else {
		deck := bandDeck[bandOf(hero.Depth)]
		if len(deck) == 0 {
			deck = bandDeck[BandShallow]
		}
		i := dice.Die(dice.Sub(seed, "draw"), 0, len(deck)) - 1
		// Skip the last few encounters, so the same card doesn't come
		// straight back.
		for k := 0; k < len(deck) && seenLately(deck[i]); k++ {
			i = (i + 1) % len(deck)
		}
		roundEnc = deck[i]
	}
	recentEnc = append(recentEnc, roundEnc)
	if len(recentEnc) > recentEncMax {
		recentEnc = recentEnc[1:]
	}
	roundOpened = now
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

// recentEncMax is how many past encounters the draw skips.
const recentEncMax = 3

func seenLately(id int) bool {
	for _, x := range recentEnc {
		if x == id {
			return true
		}
	}
	return false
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

// rollDay moves the omen to a new day if one has started.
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
