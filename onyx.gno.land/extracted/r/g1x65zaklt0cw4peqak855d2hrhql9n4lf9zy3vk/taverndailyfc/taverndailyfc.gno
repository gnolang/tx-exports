// Tavern Daily FC — free-first collectible football cards + ghost battles.
//
// A Gno realm (no deploy in this stage). Design follows
// genlayer-tavern-fc/GNO-BLUEPRINT-AUDIT.md and the commit-reveal patterns
// proven in Tavern Dice Duel v3 (domain-separated, length-prefixed SHA-256
// commitments; chain height only for deadlines, never as entropy).
//
// Core loop, gas-only, no stake, tavern takes nothing:
//   - CreateTeam: unique team name + logo template, starter squad of
//     6 soulbound players (GK, DF, MF, MF, FW, extra MF) + 2 soulbound
//     coaches (Counter-Attack, Possession).
//   - Free daily card: commit-reveal, one per UTC day, soulbound,
//     rarity odds Common/Rare/Epic/Legendary = 60/28/10/2. Every 7th
//     consecutive day also grants a Rare soulbound coach. A missed day
//     resets the streak to 1 on the next claim; no other punishment.
//   - Ghost team: SaveGhostTeam snapshots 1 GK + 1 DF + 2 MF + 1 FW +
//     1 coach (stats frozen at save time) for others to battle anytime.
//   - Ghost battle: StartGhostBattle locks the attacker's five+coach,
//     a copy of the ghost snapshot, and a secret commitment.
//     RevealGhostBattle recomputes the final result onchain from a
//     deterministic 10-round simulation; the per-round events are
//     returned by GetBattle so the frontend can replay them offchain.
//   - Points are soulbound (no transfer path exists): win 10, draw 3,
//     lose 0, capped at 30 points per attacker/ghost-owner pair per
//     UTC day. Points upgrade player cards (level cap 10).
//
// Honest limits (also in Render/README): GnoVM exposes no future block
// hash, so a daily reveal seed and a ghost-battle seed are both
// computable by the committing player before they commit (grinding).
// That is exactly why every reward here is soulbound, battles carry no
// stake, and points are pair/day capped: grinding can collect cards
// and capped points, it cannot mint sellable value. Premium tradable
// packs/marketplace are DEFERRED (see README) — the Tradable flag
// exists on every card and is always false in this version, and
// TransferCard always panics.
package taverndailyfc

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

// Positions.
const (
	PosGK    = 0
	PosDF    = 1
	PosMF    = 2
	PosFW    = 3
	PosCoach = 4
)

// Rarities. Daily odds: 60 / 28 / 10 / 2.
const (
	RarityCommon    = 0
	RarityRare      = 1
	RarityEpic      = 2
	RarityLegendary = 3
)

// Coach styles: transparent trade-offs, no strictly-best coach.
//
//	Balanced:      atk +3, def +3, poss +3
//	Counter:       atk +10, def -6, poss -4
//	Possession:    atk -4, def +2, poss +10
//	ParkTheBus:    atk -8, def +10, poss -2
const (
	StyleBalanced   = 0
	StyleCounter    = 1
	StylePossession = 2
	StyleParkTheBus = 3
)

const (
	logoTemplates    = 12 // logo template ids 0..11 (art lives in frontend)
	maxLevel         = 10
	battleRounds     = 10
	pointsWin        = 10
	pointsDraw       = 3
	pairDailyCap     = 30 // max points per attacker/ghost pair per UTC day
	battleRevealSpan = 1000
	maxPendingBattle = 5 // per attacker, storage-spam guard
	daySeconds       = 86400
)

type Card struct {
	ID        int
	Owner     address
	Position  int
	Rarity    int
	Style     int // coach style; 0 for players
	Power     int // base power; effective = Power + (Level-1)*2
	Level     int
	Spd       int
	Pow       int
	Tec       int
	Lck       int
	Soulbound bool
	Tradable  bool   // premium deferred: always false in this version
	Source    string // "starter", "daily", "streak7"
}

type Slot struct {
	CardID   int
	Position int
	Rarity   int
	Style    int
	Power    int // effective power frozen in the snapshot
	Level    int
}

type TeamSnapshot struct {
	Name    string
	Logo    int
	Version int // ghost version; 0 for a battle-locked attacker team
	GK      Slot
	DF      Slot
	MF1     Slot
	MF2     Slot
	FW      Slot
	Coach   Slot
}

type Player struct {
	Addr           address
	Name           string
	Logo           int
	CardIDs        []int
	Points         int // soulbound: no transfer function exists
	Streak         int
	LastDailyDay   int64 // UTC day index of last revealed daily; -1 = none
	DailyNonce     int
	PendingDaily   bool
	DailyCommit    string
	DailyDay       int64
	Ghost          *TeamSnapshot
	GhostVersion   int
	Wins           int
	Draws          int
	Losses         int
	PendingBattles int
}

type Battle struct {
	ID            int
	Attacker      address
	GhostOwner    address
	Home          TeamSnapshot // attacker team, locked at commit
	Away          TeamSnapshot // ghost snapshot copy, locked at commit
	Commit        string
	Secret        string // set only on reveal
	Status        int    // 0 committed, 1 settled, 2 expired
	Day           int64  // UTC day of commit (pair-cap accounting day)
	Deadline      int64  // chain height by which attacker must reveal
	HomeGoals     int
	AwayGoals     int
	RawPoints     int // 10/3/0 before the pair/day cap
	PointsAwarded int // after the cap
}

var (
	players      = map[address]*Player{}
	nameOwner    = map[string]address{} // lowercased team name -> owner
	cards        = map[int]*Card{}
	battles      = map[int]*Battle{}
	pairPoints   = map[string]int{} // "attacker|ghost|day" -> points awarded
	nextCardID   = 1
	nextBattleID = 1
	teamCount    int
	dailyClaims  int
	battlesDone  int
)

// ---- hashing / random stream (Dice Duel v3 patterns) ----

func encField(b []byte, s string) []byte {
	n := uint32(len(s))
	b = append(b, byte(n>>24), byte(n>>16), byte(n>>8), byte(n))
	return append(b, s...)
}

func encU64(b []byte, v uint64) []byte {
	return append(b,
		byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32),
		byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

func commit(secret string) string {
	h := sha256.Sum256(encField([]byte("taverndailyfc/commit/v1"), secret))
	return hex.EncodeToString(h[:])
}

// CommitOf exposes the commitment so clients can build commitments and
// verify a secret locally before revealing.
func CommitOf(secret string) string { return commit(secret) }

func requireCommitment(c string) {
	if c == "" || c == commit("") {
		panic("empty-secret commitment not allowed")
	}
}

// stream is a counter-extended SHA-256 stream with rejection sampling,
// so every draw in [0,n) is unbiased (same approach as diceStream in
// Tavern Dice Duel v3).
type stream struct {
	prefix  []byte
	counter uint32
	block   [32]byte
	idx     int // next 4-byte chunk in block; 8 = refill
}

func newStream(prefix []byte) *stream {
	return &stream{prefix: prefix, idx: 8}
}

func (s *stream) draw(n int) int {
	if n <= 0 {
		panic("draw bound must be positive")
	}
	// Largest multiple of n in 2^32; chunks at/above it are rejected.
	limit := uint64(1<<32) - (uint64(1<<32) % uint64(n))
	for i := 0; i < 4096; i++ {
		if s.idx >= 8 {
			s.block = sha256.Sum256(encU64(s.prefix, uint64(s.counter)))
			s.counter++
			s.idx = 0
		}
		v := uint32(s.block[4*s.idx])<<24 | uint32(s.block[4*s.idx+1])<<16 |
			uint32(s.block[4*s.idx+2])<<8 | uint32(s.block[4*s.idx+3])
		s.idx++
		if uint64(v) < limit {
			return int(uint64(v) % uint64(n))
		}
	}
	panic("entropy stream exhausted")
}

func today() int64 { return time.Now().Unix() / daySeconds }

func clamp(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// ---- team creation / starter squad ----

func validateName(name string) {
	if len(name) < 3 || len(name) > 20 {
		panic("team name must be 3-20 characters")
	}
	if name[0] == ' ' || name[len(name)-1] == ' ' {
		panic("team name must not start or end with a space")
	}
	prevSpace := false
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == ' '
		if !ok {
			panic("team name may only contain letters, digits and spaces")
		}
		if c == ' ' && prevSpace {
			panic("team name must not contain double spaces")
		}
		prevSpace = c == ' '
	}
}

func validateLogo(logo int) {
	if logo < 0 || logo >= logoTemplates {
		panic("logo template id out of range")
	}
}

func rarityPowerRange(rarity int) (int, int) {
	switch rarity {
	case RarityRare:
		return 65, 76
	case RarityEpic:
		return 77, 87
	case RarityLegendary:
		return 88, 97
	default:
		return 50, 64
	}
}

func mintCard(p *Player, position, rarity, style int, source string, st *stream) int {
	lo, hi := rarityPowerRange(rarity)
	power := lo + st.draw(hi-lo+1)
	id := nextCardID
	nextCardID++
	cards[id] = &Card{
		ID: id, Owner: p.Addr, Position: position, Rarity: rarity,
		Style: style, Power: power, Level: 1,
		Spd:       clamp(power-6+st.draw(13), 1, 99),
		Pow:       clamp(power-6+st.draw(13), 1, 99),
		Tec:       clamp(power-6+st.draw(13), 1, 99),
		Lck:       clamp(power-6+st.draw(13), 1, 99),
		Soulbound: true, Tradable: false, Source: source,
	}
	p.CardIDs = append(p.CardIDs, id)
	return id
}

// CreateTeam registers a unique team name (case-insensitive) with a logo
// template id (0..11) and mints the starter squad: GK, DF, MF, MF, FW,
// extra MF, plus Counter-Attack and Possession coaches — all Common,
// all soulbound. One team per address. Returns the starter card ids as
// a comma-separated string (GK,DF,MF,MF,FW,extraMF,coach,coach).
func CreateTeam(cur realm, name string, logo int) string {
	me := cur.Previous().Address()
	if _, exists := players[me]; exists {
		panic("team already created for this address")
	}
	validateName(name)
	validateLogo(logo)
	key := strings.ToLower(name)
	if _, taken := nameOwner[key]; taken {
		panic("team name already taken")
	}
	p := &Player{Addr: me, Name: name, Logo: logo, LastDailyDay: -1}
	players[me] = p
	nameOwner[key] = me
	teamCount++

	// Starter stats are deterministic per address: Common range, no
	// rarity to grind for.
	prefix := []byte("taverndailyfc/starter/v1")
	prefix = encField(prefix, me.String())
	st := newStream(prefix)
	positions := []int{PosGK, PosDF, PosMF, PosMF, PosFW, PosMF}
	out := ""
	for i := 0; i < len(positions); i++ {
		id := mintCard(p, positions[i], RarityCommon, StyleBalanced, "starter", st)
		if out != "" {
			out += ","
		}
		out += strconv.Itoa(id)
	}
	for _, style := range []int{StyleCounter, StylePossession} {
		id := mintCard(p, PosCoach, RarityCommon, style, "starter", st)
		out += "," + strconv.Itoa(id)
	}
	return out
}

// SetLogo changes the logo template id (0..11). The team name is
// immutable: it is the unique registry key.
func SetLogo(cur realm, logo int) {
	p := mustPlayer(cur.Previous().Address())
	validateLogo(logo)
	p.Logo = logo
}

// TransferCard always panics in this version: every card is soulbound
// and premium tradable cards are deferred (see README). The function
// exists so the rejection is enforced by the realm, not just hidden
// by a frontend.
func TransferCard(cur realm, cardID int, to address) {
	panic("soulbound: cards cannot be transferred (premium tradable cards deferred)")
}

// ---- free daily card (commit-reveal) ----

// CommitDaily commits a secret hash for today's free card. One commit
// per UTC day; a pending unrevealed daily blocks a new commit until it
// is revealed or expires (ExpireDaily, from commit day + 2).
func CommitDaily(cur realm, commitment string) {
	p := mustPlayer(cur.Previous().Address())
	requireCommitment(commitment)
	if p.PendingDaily {
		panic("a daily card is already committed and unrevealed")
	}
	day := today()
	if p.LastDailyDay == day {
		panic("daily card already claimed today")
	}
	p.PendingDaily = true
	p.DailyCommit = commitment
	p.DailyDay = day
	p.DailyNonce++
}

// RevealDaily reveals the committed secret and mints today's soulbound
// card. Rarity odds 60/28/10/2; position weighted GK/DF/MF/FW =
// 20/20/40/20. Streak: consecutive UTC days increment, a gap resets to
// 1; every 7th consecutive day also mints a Rare soulbound coach.
// Returns "cardId" or "cardId,coachId" on a streak-7 day.
func RevealDaily(cur realm, secret string) string {
	p := mustPlayer(cur.Previous().Address())
	if !p.PendingDaily {
		panic("no daily card committed")
	}
	if commit(secret) != p.DailyCommit {
		panic("secret does not match commitment")
	}
	if today() >= p.DailyDay+2 {
		panic("daily reveal window closed: expire it with ExpireDaily")
	}
	day := p.DailyDay
	if p.LastDailyDay == day-1 {
		p.Streak++
	} else {
		p.Streak = 1
	}
	p.LastDailyDay = day
	p.PendingDaily = false
	p.DailyCommit = ""
	dailyClaims++

	prefix := []byte("taverndailyfc/daily/v1")
	prefix = encField(prefix, secret)
	prefix = encField(prefix, p.Addr.String())
	prefix = encU64(prefix, uint64(day))
	prefix = encU64(prefix, uint64(p.DailyNonce))
	st := newStream(prefix)

	rarity := RarityCommon
	roll := st.draw(100)
	switch {
	case roll >= 98:
		rarity = RarityLegendary
	case roll >= 88:
		rarity = RarityEpic
	case roll >= 60:
		rarity = RarityRare
	}
	position := PosMF
	switch pr := st.draw(100); {
	case pr < 20:
		position = PosGK
	case pr < 40:
		position = PosDF
	case pr < 80:
		position = PosMF
	default:
		position = PosFW
	}
	id := mintCard(p, position, rarity, StyleBalanced, "daily", st)
	out := strconv.Itoa(id)
	if p.Streak%7 == 0 {
		coachID := mintCard(p, PosCoach, RarityRare, st.draw(4), "streak7", st)
		out += "," + strconv.Itoa(coachID)
	}
	return out
}

// ExpireDaily clears a pending daily whose reveal window has passed
// (callable by anyone from commit day + 2, e.g. after a lost secret).
// The committed day counts as missed: the streak is left untouched
// here and resets on the next revealed claim because of the gap.
func ExpireDaily(cur realm, owner address) {
	p := mustPlayer(owner)
	if !p.PendingDaily {
		panic("no daily card committed")
	}
	if today() < p.DailyDay+2 {
		panic("daily reveal window still open")
	}
	p.PendingDaily = false
	p.DailyCommit = ""
}

// ---- ghost team snapshot ----

func slotOf(p *Player, cardID int, wantPosition int) Slot {
	c, ok := cards[cardID]
	if !ok {
		panic("no such card")
	}
	if c.Owner != p.Addr {
		panic("card not owned by caller")
	}
	if c.Position != wantPosition {
		panic("card position does not fit this slot")
	}
	return Slot{
		CardID: c.ID, Position: c.Position, Rarity: c.Rarity,
		Style: c.Style, Power: c.Power + (c.Level-1)*2, Level: c.Level,
	}
}

func buildSnapshot(p *Player, gk, df, mf1, mf2, fw, coach int) TeamSnapshot {
	ids := []int{gk, df, mf1, mf2, fw, coach}
	for i := 0; i < len(ids); i++ {
		for j := i + 1; j < len(ids); j++ {
			if ids[i] == ids[j] {
				panic("same card used twice in team")
			}
		}
	}
	return TeamSnapshot{
		Name: p.Name, Logo: p.Logo,
		GK: slotOf(p, gk, PosGK), DF: slotOf(p, df, PosDF),
		MF1: slotOf(p, mf1, PosMF), MF2: slotOf(p, mf2, PosMF),
		FW: slotOf(p, fw, PosFW), Coach: slotOf(p, coach, PosCoach),
	}
}

// SaveGhostTeam snapshots 1 GK + 1 DF + 2 MF + 1 FW + 1 coach with
// stats frozen at save time, so later upgrades/re-saves never mutate
// a ghost that others are about to battle. Re-saving bumps the ghost
// version. Returns the new ghost version.
func SaveGhostTeam(cur realm, gk, df, mf1, mf2, fw, coach int) int {
	p := mustPlayer(cur.Previous().Address())
	snap := buildSnapshot(p, gk, df, mf1, mf2, fw, coach)
	p.GhostVersion++
	snap.Version = p.GhostVersion
	p.Ghost = &snap
	return p.GhostVersion
}

// ---- ghost battle ----

func coachBonuses(style int) (atk, def, poss int) {
	switch style {
	case StyleCounter:
		return 10, -6, -4
	case StylePossession:
		return -4, 2, 10
	case StyleParkTheBus:
		return -8, 10, -2
	default:
		return 3, 3, 3
	}
}

func teamRatings(t TeamSnapshot) (atk, def, poss int) {
	ca, cd, cp := coachBonuses(t.Coach.Style)
	mfAvg := (t.MF1.Power + t.MF2.Power) / 2
	atk = (t.FW.Power*60+mfAvg*40)/100 + ca
	def = (t.DF.Power*50+t.GK.Power*50)/100 + cd
	poss = mfAvg + cp
	return atk, def, poss
}

func snapshotFingerprint(t TeamSnapshot) string {
	slots := []Slot{t.GK, t.DF, t.MF1, t.MF2, t.FW, t.Coach}
	out := t.Name
	for i := 0; i < len(slots); i++ {
		s := slots[i]
		out += "|" + strconv.Itoa(s.CardID) + ":" + strconv.Itoa(s.Position) +
			":" + strconv.Itoa(s.Rarity) + ":" + strconv.Itoa(s.Style) +
			":" + strconv.Itoa(s.Power) + ":" + strconv.Itoa(s.Level)
	}
	return out
}

// simulate plays the deterministic 10 rounds. Each round: a possession
// roll decides who attacks (chance 50 + possDiff/2, clamped 20..80),
// then a goal roll against 35 + (atk-def)/2 percent, clamped 5..75
// (blueprint formula, integer arithmetic). Returns goals and the
// round-event string the frontend replays:
// "r1:home:goal:possRoll:goalRoll:goalChance;..." (side = attacker).
func simulate(b *Battle) (int, int, string) {
	prefix := []byte("taverndailyfc/battle/v1")
	prefix = encField(prefix, b.Secret)
	prefix = encField(prefix, b.Attacker.String())
	prefix = encField(prefix, b.GhostOwner.String())
	prefix = encU64(prefix, uint64(b.ID))
	prefix = encField(prefix, snapshotFingerprint(b.Home))
	prefix = encField(prefix, snapshotFingerprint(b.Away))
	st := newStream(prefix)

	homeAtk, homeDef, homePoss := teamRatings(b.Home)
	awayAtk, awayDef, awayPoss := teamRatings(b.Away)
	homeGoals, awayGoals := 0, 0
	events := ""
	for r := 1; r <= battleRounds; r++ {
		possChance := clamp(50+(homePoss-awayPoss)/2, 20, 80)
		possRoll := st.draw(100)
		side := "away"
		atk, def := awayAtk, homeDef
		if possRoll < possChance {
			side = "home"
			atk, def = homeAtk, awayDef
		}
		goalChance := clamp(35+(atk-def)/2, 5, 75)
		goalRoll := st.draw(100)
		outcome := "miss"
		if goalRoll < goalChance {
			outcome = "goal"
			if side == "home" {
				homeGoals++
			} else {
				awayGoals++
			}
		}
		if events != "" {
			events += ";"
		}
		events += "r" + strconv.Itoa(r) + ":" + side + ":" + outcome +
			":" + strconv.Itoa(possRoll) + ":" + strconv.Itoa(goalRoll) +
			":" + strconv.Itoa(goalChance)
	}
	return homeGoals, awayGoals, events
}

// StartGhostBattle locks the attacker's five+coach, a copy of the
// ghost owner's current ghost snapshot, and the attacker's secret
// commitment. Battling your own ghost is refused. Reveal within
// battleRevealSpan blocks or the battle can be expired for 0 points.
// Returns the battle id.
func StartGhostBattle(cur realm, ghostOwner address, gk, df, mf1, mf2, fw, coach int, commitment string) int {
	me := cur.Previous().Address()
	attacker := mustPlayer(me)
	if me == ghostOwner {
		panic("cannot battle your own ghost team")
	}
	ghost := mustPlayer(ghostOwner)
	if ghost.Ghost == nil {
		panic("ghost owner has no ghost team saved")
	}
	requireCommitment(commitment)
	if attacker.PendingBattles >= maxPendingBattle {
		panic("too many pending battles: reveal or expire one first")
	}
	home := buildSnapshot(attacker, gk, df, mf1, mf2, fw, coach)
	id := nextBattleID
	nextBattleID++
	battles[id] = &Battle{
		ID: id, Attacker: me, GhostOwner: ghostOwner,
		Home: home, Away: *ghost.Ghost, Commit: commitment,
		Status: 0, Day: today(),
		Deadline: runtime.ChainHeight() + battleRevealSpan,
	}
	attacker.PendingBattles++
	return id
}

// RevealGhostBattle reveals the secret; the realm recomputes the
// final 10-round result onchain and awards soulbound points
// (win 10 / draw 3 / lose 0) subject to the 30-points-per-pair-per-day
// cap (accounted on the commit day). Returns the battle JSON (same
// shape as GetBattle, including round events for offchain replay).
func RevealGhostBattle(cur realm, battleID int, secret string) string {
	b := mustBattle(battleID)
	if b.Status != 0 {
		panic("battle already resolved")
	}
	if cur.Previous().Address() != b.Attacker {
		panic("only the attacker can reveal")
	}
	if runtime.ChainHeight() > b.Deadline {
		panic("battle reveal window closed")
	}
	if commit(secret) != b.Commit {
		panic("secret does not match commitment")
	}
	b.Secret = secret
	homeGoals, awayGoals, _ := simulate(b)
	b.HomeGoals = homeGoals
	b.AwayGoals = awayGoals
	attacker := mustPlayer(b.Attacker)
	switch {
	case homeGoals > awayGoals:
		b.RawPoints = pointsWin
		attacker.Wins++
	case homeGoals == awayGoals:
		b.RawPoints = pointsDraw
		attacker.Draws++
	default:
		b.RawPoints = 0
		attacker.Losses++
	}
	key := b.Attacker.String() + "|" + b.GhostOwner.String() + "|" +
		strconv.FormatInt(b.Day, 10)
	awarded := b.RawPoints
	if remaining := pairDailyCap - pairPoints[key]; awarded > remaining {
		awarded = remaining
	}
	if awarded < 0 {
		awarded = 0
	}
	b.PointsAwarded = awarded
	pairPoints[key] += awarded
	attacker.Points += awarded
	attacker.PendingBattles--
	b.Status = 1
	battlesDone++
	return battleJSON(b)
}

// ExpireGhostBattle resolves a committed battle whose reveal window
// has passed: 0 points, no win/draw/loss recorded. Anyone may call it.
func ExpireGhostBattle(cur realm, battleID int) {
	b := mustBattle(battleID)
	if b.Status != 0 {
		panic("battle already resolved")
	}
	if runtime.ChainHeight() <= b.Deadline {
		panic("battle reveal window still open")
	}
	b.Status = 2
	mustPlayer(b.Attacker).PendingBattles--
}

// ---- upgrade ----

// UpgradeCost returns the soulbound-points cost to raise a player card
// from its current level (10 x level), or -1 at the level cap.
func UpgradeCost(cardID int) int {
	c := mustCard(cardID)
	if c.Level >= maxLevel {
		return -1
	}
	return 10 * c.Level
}

// UpgradePlayer spends soulbound points to raise a player card one
// level (+2 effective power, cap level 10). Coaches cannot be
// upgraded. Returns the new level.
func UpgradePlayer(cur realm, cardID int) int {
	p := mustPlayer(cur.Previous().Address())
	c := mustCard(cardID)
	if c.Owner != p.Addr {
		panic("card not owned by caller")
	}
	if c.Position == PosCoach {
		panic("coaches cannot be upgraded")
	}
	cost := UpgradeCost(cardID)
	if cost < 0 {
		panic("card already at max level")
	}
	if p.Points < cost {
		panic("not enough points")
	}
	p.Points -= cost
	c.Level++
	return c.Level
}

// ---- getters (JSON-ish strings for the frontend) ----

func mustPlayer(addr address) *Player {
	p, ok := players[addr]
	if !ok {
		panic("no team for this address")
	}
	return p
}

func mustCard(id int) *Card {
	c, ok := cards[id]
	if !ok {
		panic("no such card")
	}
	return c
}

func mustBattle(id int) *Battle {
	b, ok := battles[id]
	if !ok {
		panic("no such battle")
	}
	return b
}

func jsonEscape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			out += "\\\""
		case '\\':
			out += "\\\\"
		default:
			out += string(s[i])
		}
	}
	return out
}

func boolJSON(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func cardJSON(c *Card) string {
	return "{\"id\":" + strconv.Itoa(c.ID) +
		",\"owner\":\"" + c.Owner.String() + "\"" +
		",\"position\":" + strconv.Itoa(c.Position) +
		",\"rarity\":" + strconv.Itoa(c.Rarity) +
		",\"style\":" + strconv.Itoa(c.Style) +
		",\"power\":" + strconv.Itoa(c.Power) +
		",\"effectivePower\":" + strconv.Itoa(c.Power+(c.Level-1)*2) +
		",\"level\":" + strconv.Itoa(c.Level) +
		",\"spd\":" + strconv.Itoa(c.Spd) +
		",\"pow\":" + strconv.Itoa(c.Pow) +
		",\"tec\":" + strconv.Itoa(c.Tec) +
		",\"lck\":" + strconv.Itoa(c.Lck) +
		",\"soulbound\":" + boolJSON(c.Soulbound) +
		",\"tradable\":" + boolJSON(c.Tradable) +
		",\"source\":\"" + c.Source + "\"}"
}

// GetCard returns one card as JSON.
func GetCard(cardID int) string { return cardJSON(mustCard(cardID)) }

// GetCards returns a page of an address's cards as a JSON array
// (offset/limit; limit defaults to 50, capped at 100).
func GetCards(addr address, offset int, limit int) string {
	p := mustPlayer(addr)
	if limit <= 0 {
		limit = 50
	}
	if limit > 100 {
		limit = 100
	}
	if offset < 0 {
		offset = 0
	}
	out := "["
	taken := 0
	for i := offset; i < len(p.CardIDs) && taken < limit; i++ {
		if taken > 0 {
			out += ","
		}
		out += cardJSON(cards[p.CardIDs[i]])
		taken++
	}
	return out + "]"
}

// GetPlayer returns team, points, streak, record and daily/ghost
// status for an address as JSON.
func GetPlayer(addr address) string {
	p := mustPlayer(addr)
	day := today()
	return "{\"address\":\"" + p.Addr.String() + "\"" +
		",\"name\":\"" + jsonEscape(p.Name) + "\"" +
		",\"logo\":" + strconv.Itoa(p.Logo) +
		",\"points\":" + strconv.Itoa(p.Points) +
		",\"streak\":" + strconv.Itoa(p.Streak) +
		",\"cards\":" + strconv.Itoa(len(p.CardIDs)) +
		",\"wins\":" + strconv.Itoa(p.Wins) +
		",\"draws\":" + strconv.Itoa(p.Draws) +
		",\"losses\":" + strconv.Itoa(p.Losses) +
		",\"dailyPending\":" + boolJSON(p.PendingDaily) +
		",\"dailyClaimedToday\":" + boolJSON(p.LastDailyDay == day) +
		",\"lastDailyDay\":" + strconv.FormatInt(p.LastDailyDay, 10) +
		",\"today\":" + strconv.FormatInt(day, 10) +
		",\"hasGhost\":" + boolJSON(p.Ghost != nil) +
		",\"ghostVersion\":" + strconv.Itoa(p.GhostVersion) +
		",\"pendingBattles\":" + strconv.Itoa(p.PendingBattles) + "}"
}

// PointsOf returns the soulbound points balance.
func PointsOf(addr address) int { return mustPlayer(addr).Points }

// TeamNameOwner returns the owner address of a team name
// (case-insensitive), or "" if the name is free.
func TeamNameOwner(name string) string {
	owner, ok := nameOwner[strings.ToLower(name)]
	if !ok {
		return ""
	}
	return owner.String()
}

func slotJSON(s Slot) string {
	return "{\"cardId\":" + strconv.Itoa(s.CardID) +
		",\"position\":" + strconv.Itoa(s.Position) +
		",\"rarity\":" + strconv.Itoa(s.Rarity) +
		",\"style\":" + strconv.Itoa(s.Style) +
		",\"power\":" + strconv.Itoa(s.Power) +
		",\"level\":" + strconv.Itoa(s.Level) + "}"
}

func snapshotJSON(t TeamSnapshot) string {
	atk, def, poss := teamRatings(t)
	return "{\"name\":\"" + jsonEscape(t.Name) + "\"" +
		",\"logo\":" + strconv.Itoa(t.Logo) +
		",\"version\":" + strconv.Itoa(t.Version) +
		",\"gk\":" + slotJSON(t.GK) +
		",\"df\":" + slotJSON(t.DF) +
		",\"mf1\":" + slotJSON(t.MF1) +
		",\"mf2\":" + slotJSON(t.MF2) +
		",\"fw\":" + slotJSON(t.FW) +
		",\"coach\":" + slotJSON(t.Coach) +
		",\"attack\":" + strconv.Itoa(atk) +
		",\"defense\":" + strconv.Itoa(def) +
		",\"possession\":" + strconv.Itoa(poss) + "}"
}

// GetGhost returns the saved ghost snapshot as JSON, or "null".
func GetGhost(addr address) string {
	p := mustPlayer(addr)
	if p.Ghost == nil {
		return "null"
	}
	return snapshotJSON(*p.Ghost)
}

// ListGhosts returns a JSON array of teams that have a ghost saved,
// for opponent discovery. Iteration order is unspecified; the
// frontend should sort. limit defaults to 20, capped at 50.
func ListGhosts(offset int, limit int) string {
	if limit <= 0 {
		limit = 20
	}
	if limit > 50 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}
	out := "["
	seen := 0
	taken := 0
	for _, p := range players {
		if p.Ghost == nil || taken >= limit {
			continue
		}
		if seen < offset {
			seen++
			continue
		}
		seen++
		if taken > 0 {
			out += ","
		}
		out += "{\"address\":\"" + p.Addr.String() + "\"" +
			",\"name\":\"" + jsonEscape(p.Name) + "\"" +
			",\"logo\":" + strconv.Itoa(p.Logo) +
			",\"ghostVersion\":" + strconv.Itoa(p.GhostVersion) +
			",\"wins\":" + strconv.Itoa(p.Wins) +
			",\"draws\":" + strconv.Itoa(p.Draws) +
			",\"losses\":" + strconv.Itoa(p.Losses) + "}"
		taken++
	}
	return out + "]"
}

func battleJSON(b *Battle) string {
	status := "committed"
	rounds := ""
	if b.Status == 1 {
		status = "settled"
		_, _, rounds = simulate(b)
	} else if b.Status == 2 {
		status = "expired"
	}
	return "{\"id\":" + strconv.Itoa(b.ID) +
		",\"status\":\"" + status + "\"" +
		",\"attacker\":\"" + b.Attacker.String() + "\"" +
		",\"ghostOwner\":\"" + b.GhostOwner.String() + "\"" +
		",\"day\":" + strconv.FormatInt(b.Day, 10) +
		",\"deadline\":" + strconv.FormatInt(b.Deadline, 10) +
		",\"home\":" + snapshotJSON(b.Home) +
		",\"away\":" + snapshotJSON(b.Away) +
		",\"homeGoals\":" + strconv.Itoa(b.HomeGoals) +
		",\"awayGoals\":" + strconv.Itoa(b.AwayGoals) +
		",\"rawPoints\":" + strconv.Itoa(b.RawPoints) +
		",\"pointsAwarded\":" + strconv.Itoa(b.PointsAwarded) +
		",\"rounds\":\"" + rounds + "\"}"
}

// GetBattle returns one battle as JSON. Round events are present only
// after settlement (they are recomputed from the revealed secret);
// the secret itself is never returned.
func GetBattle(battleID int) string { return battleJSON(mustBattle(battleID)) }

// BattleCount returns how many battles have ever been started.
func BattleCount() int { return nextBattleID - 1 }

// CardCount returns how many cards have ever been minted.
func CardCount() int { return nextCardID - 1 }

// TeamCount returns how many teams exist.
func TeamCount() int { return teamCount }

// Config returns the game constants as JSON for the frontend.
func Config() string {
	return "{\"logoTemplates\":" + strconv.Itoa(logoTemplates) +
		",\"dailyOdds\":[60,28,10,2]" +
		",\"dailyPositionWeights\":[20,20,40,20]" +
		",\"streakCoachEvery\":7" +
		",\"battleRounds\":" + strconv.Itoa(battleRounds) +
		",\"pointsWin\":" + strconv.Itoa(pointsWin) +
		",\"pointsDraw\":" + strconv.Itoa(pointsDraw) +
		",\"pairDailyCap\":" + strconv.Itoa(pairDailyCap) +
		",\"maxLevel\":" + strconv.Itoa(maxLevel) +
		",\"upgradeCostPerLevel\":10" +
		",\"battleRevealSpan\":" + strconv.Itoa(battleRevealSpan) +
		",\"premium\":\"deferred\"}"
}

// Render shows aggregate state and the rules. The path is attacker
// controlled and is never reflected into the output.
func Render(path string) string {
	out := "# Tavern Daily FC\n\n"
	out += "Free-first collectible football: create a team, claim a free soulbound card every day (gas only), save a ghost team, and battle other ghosts anytime. No stake, no fees — the tavern takes nothing.\n\n"
	out += "Teams: " + strconv.Itoa(teamCount) +
		" · cards minted: " + strconv.Itoa(nextCardID-1) +
		" · daily claims: " + strconv.Itoa(dailyClaims) +
		" · battles settled: " + strconv.Itoa(battlesDone) + "\n\n"
	out += "## Rules\n\n"
	out += "- Starter squad: GK, DF, MF, MF, FW, extra MF + Counter-Attack and Possession coaches, all Common and soulbound.\n"
	out += "- Daily card: commit-reveal, one per UTC day, soulbound. Rarity odds Common 60% / Rare 28% / Epic 10% / Legendary 2%. Every 7th consecutive day also grants a Rare soulbound coach; a missed day resets the streak, nothing else is punished.\n"
	out += "- Ghost battle: 1 GK + 1 DF + 2 MF + 1 FW + 1 coach vs a saved ghost snapshot, 10 deterministic rounds recomputed onchain at reveal. Coach styles trade off attack/defense/possession (Counter +10/-6/-4, Possession -4/+2/+10, Park the Bus -8/+10/-2, Balanced +3/+3/+3).\n"
	out += "- Points are soulbound: win 10, draw 3, lose 0, at most 30 per attacker/ghost pair per UTC day. Points upgrade player cards (+2 power per level, cap level 10, cost 10 x level).\n"
	out += "- Cards cannot be transferred. Premium tradable packs and a marketplace are deferred — nothing here can be sold, and no reward is promised.\n"
	out += "- Honest note: GnoVM has no future block hash, so a determined player can pre-compute daily/battle outcomes from their own secret. Rewards are soulbound and capped for exactly that reason; grinding mints no sellable value.\n"
	return out
}
