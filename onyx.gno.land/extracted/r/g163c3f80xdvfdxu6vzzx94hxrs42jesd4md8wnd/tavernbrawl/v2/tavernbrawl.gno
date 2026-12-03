// Package tavernbrawl is a fighting game of mind games on Gno.land.
//
// Each round both fighters pick a secret move at the same time. Moves are
// sealed as hashes first and opened afterwards, so nobody can change a move
// after seeing the other one.
//
// Two kinds of fight:
//
//   - Duels: two players lock the same stake in GNOT. Both seal a move, both
//     open it, and the realm resolves the round. Knock the other gnome out and
//     the realm pays you the pot minus a 2% tavern fee.
//   - Boss fights: free fights against the house's gnomes (Pip, Bramble,
//     Old Tock). The house seals the boss's move first, you send yours, then
//     the house must open its seal. Beat a boss to earn XP and unlock the next
//     tavern.
//
// If anyone stops answering, the other side can claim the fight once the
// round's deadline (in blocks) has passed.
package tavernbrawl

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	rules "gno.land/p/g163c3f80xdvfdxu6vzzx94hxrs42jesd4md8wnd/brawlrules/v0"
)

const (
	Denom        = "ugnot"
	FeeBps       = 200 // 2% of the pot
	MaxStake     = int64(1_000_000_000)
	MaxRounds    = 40
	ActionWindow = int64(300) // blocks the house has to act in a boss fight

	// Chess clock: each player has their own time bank, in seconds of block
	// time. A clock runs only while the game is waiting for that player.
	StartClock     = int64(90) // seconds each player starts with
	ClockIncrement = int64(10) // seconds added to each player every new round
	MinSaltLen     = 16
	recentMax      = 20
)

// Fight phases.
const (
	PhaseOpen        = "open"         // duel waiting for an opponent
	PhaseCommit      = "commit"       // duel: both seal a move
	PhaseReveal      = "reveal"       // duel: both open their seal
	PhaseHouse       = "house"        // boss: waiting for the house to seal
	PhasePlayer      = "player"       // boss: waiting for the player's move
	PhaseHouseReveal = "house-reveal" // boss: waiting for the house to open its seal
	PhaseDone        = "done"
	PhaseCancelled   = "cancelled"
)

// Stage is one tavern of the boss campaign.
type Stage struct {
	ID       string
	Name     string
	Boss     string
	BossHP   int64
	XP       int64
	Rules    rules.Rules
	Requires string      // stage that must be cleared first
	Charm    rules.Charm // earned the first time the stage is cleared
}

var stages = []Stage{
	{ID: "rusty", Name: "The Rusty Mug", Boss: "Pip", BossHP: 90, XP: 100, Rules: rules.Rules{PowerMult: 1}, Charm: rules.LuckyMug},
	{ID: "mush", Name: "Mushroom Inn", Boss: "Bramble", BossHP: 100, XP: 150, Rules: rules.Rules{PowerMult: 2}, Requires: "rusty", Charm: rules.ThickGloves},
	{ID: "frost", Name: "Frost Lodge", Boss: "Old Tock", BossHP: 110, XP: 200, Rules: rules.Rules{PowerMult: 1, Ice: true}, Requires: "mush", Charm: rules.FrostBoots},
}

// Round is one finished exchange, kept so anyone can replay the fight.
type Round struct {
	N     int
	Moves [2]rules.Move
	Out   rules.Outcome
	HP    [2]int64
}

// Fight is a duel or a boss fight. Side 0 is the player who started it.
type Fight struct {
	ID        int
	Boss      bool
	Stage     string
	Players   [2]address
	HP        [2]int64
	MaxHP     [2]int64
	Pow       [2]int64
	Stake     int64
	Rules     rules.Rules
	Fighters  [2]rules.Fighter // class and charm each side brought (stage 3)
	Phase     string
	Round     int
	Commits   [2]string
	Moves     [2]rules.Move
	Acted     [2]bool
	Deadline  int64    // block height: the house's deadline in boss fights
	Clock     [2]int64 // seconds left on each player's clock, as of TurnStart
	TurnStart [2]int64 // block time (unix seconds) when each running clock started
	Running   [2]bool  // whose clock is running now
	Winner    int      // -1 not decided, 0 or 1, 2 for a draw
	EndReason string
	History   []Round
	Created   int64
}

// Profile is a player's record, kept on-chain.
type Profile struct {
	Addr       address
	Name       string
	XP         int64
	BossWins   int
	BossLosses int
	DuelWins   int
	DuelLosses int
	Earned     int64 // net GNOT won in duels, in ugnot
	Cleared    []string
	GoldenHat  bool
	Class      rules.Class   // brawler, tank or trickster; new fighters start as brawler
	Charms     []rules.Charm // charms earned from bosses
	Equipped   rules.Charm   // the one charm brought into fights
}

var (
	admin    address
	house    address
	fights   avl.Tree // padded id -> *Fight
	profiles avl.Tree // address -> *Profile
	nextID   int
	feesHeld int64
	recent   []int // ids of recently finished fights, newest last

	houseTimeouts int // boss fights the house left unfinished, shown on the page
)

func init() {
	admin = unsafe.OriginCaller()
	house = admin
}

/* ---------------- duels ---------------- */

// CreateDuel opens a duel. Send exactly `stake` ugnot with the call
// (0 for a friendly fight). Returns the fight id.
func CreateDuel(cur realm, stake int64) int {
	requireUser(cur)
	caller := cur.Previous().Address()
	if stake < 0 || stake > MaxStake {
		panic("stake out of range")
	}
	if sentUgnot() != stake {
		panic("send exactly the stake in ugnot")
	}
	fa := fighterOf(getProfile(caller))
	nextID++
	f := &Fight{
		ID:       nextID,
		Stage:    "duel",
		Players:  [2]address{caller, address("")},
		Fighters: [2]rules.Fighter{fa, rules.Fighter{}},
		HP:       [2]int64{rules.MaxHP(fa), 0},
		MaxHP:    [2]int64{rules.MaxHP(fa), 0},
		Stake:    stake,
		Rules:    rules.Rules{PowerMult: 1},
		Phase:    PhaseOpen,
		Winner:   -1,
		Created:  runtime.ChainHeight(),
	}
	fights.Set(fkey(f.ID), f)
	chain.Emit("DuelCreated", "id", strconv.Itoa(f.ID), "stake", strconv.FormatInt(stake, 10))
	return f.ID
}

// CancelDuel takes back an open duel nobody has joined yet.
func CancelDuel(cur realm, id int) {
	f := mustFight(id)
	if f.Phase != PhaseOpen {
		panic("duel is not open")
	}
	if cur.Previous().Address() != f.Players[0] {
		panic("only the creator can cancel")
	}
	f.Phase = PhaseCancelled
	f.EndReason = "cancelled"
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pay(bk, cur.Address(), f.Players[0], f.Stake)
	chain.Emit("DuelCancelled", "id", strconv.Itoa(id))
}

// JoinDuel accepts an open duel. Send exactly the duel's stake.
func JoinDuel(cur realm, id int) {
	requireUser(cur)
	f := mustFight(id)
	caller := cur.Previous().Address()
	if f.Phase != PhaseOpen {
		panic("duel is not open")
	}
	if caller == f.Players[0] {
		panic("you can't fight yourself")
	}
	if sentUgnot() != f.Stake {
		panic("send exactly the duel's stake in ugnot")
	}
	f.Players[1] = caller
	fb := fighterOf(getProfile(caller))
	f.Fighters[1] = fb
	f.HP[1] = rules.MaxHP(fb)
	f.MaxHP[1] = f.HP[1]
	f.Round = 1
	f.Phase = PhaseCommit
	f.Clock = [2]int64{StartClock, StartClock}
	startClock(f, 0)
	startClock(f, 1)
	chain.Emit("DuelJoined", "id", strconv.Itoa(id))
}

// Commit seals your move for this round of a duel.
// hash = CommitHash(id, round, yourAddress, move, salt), computed on your device.
func Commit(cur realm, id int, hash string) {
	f := mustFight(id)
	if f.Boss || f.Phase != PhaseCommit {
		panic("not the time to seal a move")
	}
	s := mustSide(f, cur.Previous().Address())
	if f.Acted[s] {
		panic("you already sealed this round")
	}
	if len(hash) != 64 {
		panic("hash must be 64 hex characters")
	}
	stopClock(f, s)
	f.Commits[s] = hash
	f.Acted[s] = true
	if f.Acted[0] && f.Acted[1] {
		f.Phase = PhaseReveal
		f.Acted = [2]bool{false, false}
		startClock(f, 0)
		startClock(f, 1)
	}
	chain.Emit("Sealed", "id", strconv.Itoa(id), "round", strconv.Itoa(f.Round), "side", strconv.Itoa(s))
}

// Reveal opens your seal. The move and salt must match what you sealed.
// A Special opened without full power turns into a fumble.
func Reveal(cur realm, id int, move, salt string) {
	f := mustFight(id)
	if f.Boss || f.Phase != PhaseReveal {
		panic("not the time to open a seal")
	}
	caller := cur.Previous().Address()
	s := mustSide(f, caller)
	if f.Acted[s] {
		panic("you already opened your seal")
	}
	m := mustMove(move)
	checkSalt(salt)
	if CommitHash(f.ID, f.Round, caller, move, salt) != f.Commits[s] {
		panic("reveal does not match your seal")
	}
	if m == rules.Special && f.Pow[s] < rules.MaxPower {
		m = rules.Fumble
	}
	stopClock(f, s)
	f.Moves[s] = m
	f.Acted[s] = true
	if f.Acted[0] && f.Acted[1] {
		applyRound(f)
		if f.Phase == PhaseDone {
			bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
			settle(bk, cur.Address(), f)
		}
	}
}

/* ---------------- boss fights ---------------- */

// StartBoss starts a free fight against a tavern's boss. Stages unlock in order.
func StartBoss(cur realm, stageID string) int {
	requireUser(cur)
	caller := cur.Previous().Address()
	st := mustStage(stageID)
	p := getProfile(caller)
	if st.Requires != "" && !hasCleared(p, st.Requires) {
		panic("clear " + st.Requires + " first")
	}
	fa := fighterOf(p)
	nextID++
	f := &Fight{
		ID:       nextID,
		Boss:     true,
		Stage:    st.ID,
		Players:  [2]address{caller, house},
		Fighters: [2]rules.Fighter{fa, rules.Fighter{}},
		HP:       [2]int64{rules.MaxHP(fa), st.BossHP},
		MaxHP:    [2]int64{rules.MaxHP(fa), st.BossHP},
		Rules:    st.Rules,
		Clock:    [2]int64{StartClock, 0},
		Phase:    PhaseHouse,
		Round:    1,
		Winner:   -1,
		Deadline: runtime.ChainHeight() + ActionWindow,
		Created:  runtime.ChainHeight(),
	}
	fights.Set(fkey(f.ID), f)
	chain.Emit("BossStarted", "id", strconv.Itoa(f.ID), "stage", st.ID)
	return f.ID
}

// HouseCommit is called by the house to seal the boss's move for this round.
func HouseCommit(cur realm, id int, hash string) {
	f := mustFight(id)
	requireHouse(cur)
	if !f.Boss || f.Phase != PhaseHouse {
		panic("not the time for the house to seal")
	}
	if len(hash) != 64 {
		panic("hash must be 64 hex characters")
	}
	f.Commits[1] = hash
	f.Phase = PhasePlayer
	startClock(f, 0)
}

// Play sends your move in a boss fight. The boss's move is already sealed.
func Play(cur realm, id int, move string) {
	f := mustFight(id)
	if !f.Boss || f.Phase != PhasePlayer {
		panic("not your turn")
	}
	if cur.Previous().Address() != f.Players[0] {
		panic("not your fight")
	}
	m := mustMove(move)
	if m == rules.Special && f.Pow[0] < rules.MaxPower {
		panic("your power bar is not full")
	}
	stopClock(f, 0)
	f.Moves[0] = m
	f.Phase = PhaseHouseReveal
	f.Deadline = runtime.ChainHeight() + ActionWindow
	chain.Emit("Played", "id", strconv.Itoa(id), "round", strconv.Itoa(f.Round), "move", move)
}

// HouseReveal opens the boss's seal and resolves the round. To save a
// transaction, the house can pass the seal for the next round in nextHash.
func HouseReveal(cur realm, id int, move, salt, nextHash string) {
	f := mustFight(id)
	requireHouse(cur)
	if !f.Boss || f.Phase != PhaseHouseReveal {
		panic("not the time for the house to open its seal")
	}
	m := mustMove(move)
	checkSalt(salt)
	if CommitHash(f.ID, f.Round, f.Players[1], move, salt) != f.Commits[1] {
		panic("house reveal does not match its seal")
	}
	if m == rules.Special && f.Pow[1] < rules.MaxPower {
		m = rules.Fumble
	}
	f.Moves[1] = m
	applyRound(f)
	if f.Phase == PhaseDone {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		settle(bk, cur.Address(), f)
		return
	}
	if nextHash != "" {
		if len(nextHash) != 64 {
			panic("hash must be 64 hex characters")
		}
		f.Commits[1] = nextHash
		f.Phase = PhasePlayer
		startClock(f, 0)
	}
}

/* ---------------- timeouts ---------------- */

// ClaimTimeout ends a fight where someone ran out of time. Anyone may call it.
//   - Duels: a player whose clock hit zero loses, and the other player gets the
//     pot. If both clocks hit zero, it's a draw and both stakes are refunded.
//   - Boss fights: a player whose clock hit zero loses. If the house misses its
//     deadline, the fight is void and the stall is counted in public.
func ClaimTimeout(cur realm, id int) {
	f := mustFight(id)
	if f.Phase == PhaseOpen || f.Phase == PhaseDone || f.Phase == PhaseCancelled {
		panic("fight is not running")
	}
	if f.Boss && (f.Phase == PhaseHouse || f.Phase == PhaseHouseReveal) {
		if runtime.ChainHeight() <= f.Deadline {
			panic("the house still has time")
		}
		// The house can stall but never fake a result.
		f.Winner = 2
		f.EndReason = "house timed out"
		houseTimeouts++
	} else {
		out0, out1 := outOfTime(f, 0), outOfTime(f, 1)
		switch {
		case out0 && out1:
			f.Winner = 2
		case out0:
			f.Winner = 1
		case out1:
			f.Winner = 0
		default:
			panic("nobody is out of time yet")
		}
		f.EndReason = "out of time"
	}
	f.Phase = PhaseDone
	f.Running = [2]bool{false, false}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	settle(bk, cur.Address(), f)
}

/* ---------------- chess clock ---------------- */

func now() int64 { return time.Now().Unix() }

func startClock(f *Fight, side int) {
	f.Running[side] = true
	f.TurnStart[side] = now()
}

// stopClock charges a player for the time they took. Acting after your clock
// ran out is refused: the other player can claim the win instead.
func stopClock(f *Fight, side int) {
	if !f.Running[side] {
		return
	}
	used := now() - f.TurnStart[side]
	if used > f.Clock[side] {
		panic("your clock ran out")
	}
	f.Clock[side] -= used
	f.Running[side] = false
}

// ClockLeft is how many seconds a player has left right now.
func clockLeft(f *Fight, side int) int64 {
	if !f.Running[side] {
		return f.Clock[side]
	}
	left := f.Clock[side] - (now() - f.TurnStart[side])
	if left < 0 {
		return 0
	}
	return left
}

func outOfTime(f *Fight, side int) bool {
	return f.Running[side] && now()-f.TurnStart[side] > f.Clock[side]
}

/* ---------------- profiles & admin ---------------- */

// SetName sets your fighter name: 1-20 letters, digits, spaces, - or _.
func SetName(cur realm, name string) {
	if len(name) < 1 || len(name) > 20 {
		panic("name must be 1-20 characters")
	}
	for _, c := range name {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_'
		if !ok {
			panic("name has a character that is not allowed")
		}
	}
	getProfile(cur.Previous().Address()).Name = name
}

// SetClass picks your gnome class: brawler, tank or trickster.
// Fights already running keep the class you started them with.
func SetClass(cur realm, class string) {
	c, ok := rules.ParseClass(class)
	if !ok {
		panic("unknown class: use brawler, tank or trickster")
	}
	getProfile(cur.Previous().Address()).Class = c
}

// EquipCharm puts one of your charms in your charm slot, or "none" to empty it.
// Charms are earned by beating bosses.
func EquipCharm(cur realm, charm string) {
	c, ok := rules.ParseCharm(charm)
	if !ok {
		panic("unknown charm: use lucky-mug, thick-gloves, frost-boots or none")
	}
	p := getProfile(cur.Previous().Address())
	if c != rules.NoCharm && !ownsCharm(p, c) {
		panic("you don't have that charm yet")
	}
	p.Equipped = c
}

// SetHouse changes the address that plays the bosses. Admin only.
func SetHouse(cur realm, a address) {
	requireAdmin(cur)
	house = a
}

// SetAdmin hands the admin role to another address. Admin only.
func SetAdmin(cur realm, a address) {
	requireAdmin(cur)
	admin = a
}

// WithdrawFees sends the collected tavern fees. Admin only.
func WithdrawFees(cur realm, to address) {
	requireAdmin(cur)
	amt := feesHeld
	feesHeld = 0
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	pay(bk, cur.Address(), to, amt)
}

/* ---------------- game logic ---------------- */

func applyRound(f *Fight) {
	o := rules.Resolve(f.Moves[0], f.Moves[1], f.Fighters[0], f.Fighters[1], f.Rules)
	for i := 0; i < 2; i++ {
		if f.Moves[i] == rules.Special {
			f.Pow[i] = 0
		}
	}
	for i := 0; i < 2; i++ {
		f.HP[i] -= o.Damage[i]
		if f.HP[i] < 0 {
			f.HP[i] = 0
		}
		if f.HP[i] > 0 {
			f.HP[i] += o.Heal[i]
			if f.HP[i] > f.MaxHP[i] {
				f.HP[i] = f.MaxHP[i]
			}
		}
		// Pickpocket: take power from the other side.
		if o.Steal[i] > 0 {
			taken := o.Steal[i]
			if taken > f.Pow[1-i] {
				taken = f.Pow[1-i]
			}
			f.Pow[1-i] -= taken
			f.Pow[i] += taken
		}
	}
	for i := 0; i < 2; i++ {
		f.Pow[i] += o.Power[i]
		if f.Pow[i] > rules.MaxPower {
			f.Pow[i] = rules.MaxPower
		}
	}
	f.History = append(f.History, Round{N: f.Round, Moves: f.Moves, Out: o, HP: f.HP})
	chain.Emit("Round", "id", strconv.Itoa(f.ID), "round", strconv.Itoa(f.Round),
		"a", f.Moves[0].String(), "b", f.Moves[1].String(),
		"hpA", strconv.FormatInt(f.HP[0], 10), "hpB", strconv.FormatInt(f.HP[1], 10))

	ko0, ko1 := f.HP[0] == 0, f.HP[1] == 0
	switch {
	case ko0 && ko1:
		f.Winner, f.EndReason = 2, "double knockout"
	case ko1:
		f.Winner, f.EndReason = 0, "knockout"
	case ko0:
		f.Winner, f.EndReason = 1, "knockout"
	case f.Round >= MaxRounds:
		// Compare health as a share of each side's max HP.
		a, b := f.HP[0]*f.MaxHP[1], f.HP[1]*f.MaxHP[0]
		f.EndReason = "last round"
		if a > b {
			f.Winner = 0
		} else if b > a {
			f.Winner = 1
		} else {
			f.Winner = 2
		}
	}
	if f.Winner != -1 {
		f.Phase = PhaseDone
		return
	}
	f.Round++
	f.Commits = [2]string{"", ""}
	f.Moves = [2]rules.Move{rules.Fumble, rules.Fumble}
	f.Acted = [2]bool{false, false}
	f.Deadline = runtime.ChainHeight() + ActionWindow
	f.Clock[0] += ClockIncrement
	if f.Boss {
		f.Phase = PhaseHouse
	} else {
		f.Clock[1] += ClockIncrement
		f.Phase = PhaseCommit
		startClock(f, 0)
		startClock(f, 1)
	}
}

// settle pays out and updates profiles once a fight is done.
func settle(bk banker.Banker, self address, f *Fight) {
	recent = append(recent, f.ID)
	if len(recent) > recentMax {
		recent = recent[len(recent)-recentMax:]
	}
	chain.Emit("FightOver", "id", strconv.Itoa(f.ID), "winner", strconv.Itoa(f.Winner), "reason", f.EndReason)

	if f.Boss {
		p := getProfile(f.Players[0])
		if f.Winner == 0 {
			p.BossWins++
			st := mustStage(f.Stage)
			if hasCleared(p, st.ID) {
				p.XP += st.XP / 4
			} else {
				p.XP += st.XP
				p.Cleared = append(p.Cleared, st.ID)
				if st.Charm != rules.NoCharm && !ownsCharm(p, st.Charm) {
					p.Charms = append(p.Charms, st.Charm)
				}
			}
			if st.ID == "frost" {
				p.GoldenHat = true
			}
		} else if f.Winner == 1 {
			p.BossLosses++
		}
		return
	}

	pot := f.Stake * 2
	if f.Winner == 2 {
		pay(bk, self, f.Players[0], f.Stake)
		pay(bk, self, f.Players[1], f.Stake)
		return
	}
	fee := pot * FeeBps / 10000
	feesHeld += fee
	winner, loser := f.Players[f.Winner], f.Players[1-f.Winner]
	pay(bk, self, winner, pot-fee)
	pw, pl := getProfile(winner), getProfile(loser)
	pw.DuelWins++
	pw.XP += 25
	pw.Earned += pot - fee - f.Stake
	pl.DuelLosses++
	pl.Earned -= f.Stake
}

/* ---------------- helpers ---------------- */

// CommitHash is the seal for a move. Compute it on your own device, never on a
// node, or the node sees your move. Format:
// sha256("tavernbrawl|<id>|<round>|<address>|<move>|<salt>") in hex.
// The address is inside the hash, so copying another player's seal is useless.
func CommitHash(id int, round int, player address, move, salt string) string {
	h := sha256.Sum256([]byte("tavernbrawl|" + strconv.Itoa(id) + "|" + strconv.Itoa(round) + "|" + string(player) + "|" + move + "|" + salt))
	return toHex(h[:])
}

func pay(bk banker.Banker, from, to address, amt int64) {
	if amt <= 0 {
		return
	}
	bk.SendCoins(from, to, chain.Coins{{Denom, amt}})
}

func sentUgnot() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != Denom {
			panic("only ugnot is accepted")
		}
		total += c.Amount
	}
	return total
}

func requireUser(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from your wallet")
	}
}

func requireHouse(cur realm) {
	if cur.Previous().Address() != house {
		panic("only the house can do this")
	}
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
}

func checkSalt(salt string) {
	if len(salt) < MinSaltLen || strings.Contains(salt, "|") {
		panic("salt must be at least 16 characters and contain no |")
	}
}

func mustMove(s string) rules.Move {
	m, ok := rules.ParseMove(s)
	if !ok {
		panic("unknown move: use punch, kick, grab, block or special")
	}
	return m
}

func mustFight(id int) *Fight {
	v := fights.Get(fkey(id))
	ok := v != nil
	if !ok {
		panic("fight not found")
	}
	return v.(*Fight)
}

func mustSide(f *Fight, a address) int {
	if f.Players[0] == a {
		return 0
	}
	if f.Players[1] == a {
		return 1
	}
	panic("you are not in this fight")
}

func mustStage(id string) Stage {
	for _, s := range stages {
		if s.ID == id {
			return s
		}
	}
	panic("unknown stage")
}

func getProfile(a address) *Profile {
	if v := profiles.Get(string(a)); v != nil {
		return v.(*Profile)
	}
	p := &Profile{Addr: a, Class: rules.Brawler}
	profiles.Set(string(a), p)
	return p
}

// fighterOf is what a player brings into a new fight: their class and charm.
func fighterOf(p *Profile) rules.Fighter {
	return rules.Fighter{Class: p.Class, Charm: p.Equipped}
}

func ownsCharm(p *Profile, c rules.Charm) bool {
	for _, have := range p.Charms {
		if have == c {
			return true
		}
	}
	return false
}

func hasCleared(p *Profile, id string) bool {
	for _, c := range p.Cleared {
		if c == id {
			return true
		}
	}
	return false
}

func fkey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

const hexDigits = "0123456789abcdef"

func toHex(b []byte) string {
	out := make([]byte, len(b)*2)
	for i, x := range b {
		out[i*2] = hexDigits[x>>4]
		out[i*2+1] = hexDigits[x&15]
	}
	return string(out)
}
