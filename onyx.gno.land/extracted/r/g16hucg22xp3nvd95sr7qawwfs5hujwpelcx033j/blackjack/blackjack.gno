// BLACKJACK DOJO. Blackjack on Gno.land Onyx testnet. The Tap Dojo
// tap game is fully replaced: no taps, no energy, no boss. The 10
// original fighters stay as the player's avatar at the table, and
// the tap sound stays, now played on deal, Hit, Stand, Double and
// win. Two modes, both on chain.
//
// AI MODE (free chips): every player starts with 1000 free chips
// and refills free to 1000 when broke or below the smallest bet. Bet 10, 25, 50 or 100 chips.
// Win pays 1:1, blackjack pays 3:2, push returns the bet. Dealer
// stands on all 17s. No Split, no Insurance. Win +20 BJ XP,
// blackjack +30, push +5, lose 0. Level n to n+1 needs 20 XP, so
// level 20 needs 380 XP total, reachable in roughly 30 to 50 hands.
// Milestones are one-time GNOT claims from a builder-seeded pot:
// level 20 pays 10 GNOT, 50 pays 20, 70 pays 30, 90 pays 40, 100
// pays 50 GNOT and unlocks fighter 11. A claim panics when the pot
// is empty, it never pays from nothing.
//
// PVP MODE (real testnet GNOT stakes): Quick Match queue, fixed
// tiers 1, 5 or 10 GNOT per player, matched only within the same
// tier. Each stake is escrowed in the realm when the match starts.
// Both players play one hand against the dealer from the same
// shuffled deck. Better hand wins, tie refunds both stakes in full
// with no fee. Winner takes 90% of the pot, the builder takes 10%,
// sent on resolution. Winner +40 BJ XP, loser +10, tie +10 each.
// If a player does not finish their hand within 600 blocks, anyone
// can call ClaimTimeout and the other player wins the pot. No match
// can leave stakes locked forever.
//
// Randomness is demo-grade: the deck shuffle is seeded from block
// height plus the player address plus the game or match id. Height
// is public, so it is predictable. Good enough for testnet, never
// for real money.
//
// Testnet only. No real money in AI mode, chips are a game number,
// not a token. PvP stakes are testnet GNOT only.
//
// Caller identity: every tx function reads the caller from
// cur.Previous().Address(), never from a frontend-supplied address.
// Payments are verified with unsafe.OriginSend() paired with
// cur.Previous().IsUserCall(), per the stdlib security guidance.
package blackjack

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	startChips      = 1000
	xpPerLevel      = 20 // XP to go from level n to n+1, flat
	pvpTimeout      = 600 // blocks a PvP hand may stay unfinished
	builderFeePct   = 10  // percent of a PvP pot paid to the builder
	builderAddrStr  = "g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j"
)

var builderAddr = address(builderAddrStr)

var milestonePot int64 // ugnot seeded by the builder, pays milestones only

type playerState struct {
	user       address
	level      int
	xp         int64 // lifetime BJ XP, drives level and leaderboard
	chips      int
	fighter    int
	unlocked   map[int]bool
	claimed    map[int]bool // milestone level -> claimed
	hands      int
	aiWins     int
	blackjacks int
	pushes     int
	pvpWins    int
	pvpLosses  int
}

var players = map[string]*playerState{}

// fighterDef is the static table of the 11 fighters. Commons 1-3
// are the starter pool. Rares unlock at level 5, Epics at 10,
// Legendary at 20. Fighter 11 unlocks only at level 100, through
// the level 100 milestone claim.
type fighterDef struct {
	id     int
	name   string
	title  string
	rarity string
}

func fighterDefByID(id int) fighterDef {
	switch id {
	case 1:
		return fighterDef{1, "Daichi Mori", "Iron Fist", "Common"}
	case 2:
		return fighterDef{2, "Yuna Hayate", "Swift Gale", "Common"}
	case 3:
		return fighterDef{3, "Takeshi Goro", "Stone Wall", "Common"}
	case 4:
		return fighterDef{4, "Sakura Hana", "Blossom Blade", "Rare"}
	case 5:
		return fighterDef{5, "Kenta Rai", "Thunder Step", "Rare"}
	case 6:
		return fighterDef{6, "Mika Tsukino", "Silent Moon", "Rare"}
	case 7:
		return fighterDef{7, "Haruto Kagura", "Crimson Dragon", "Epic"}
	case 8:
		return fighterDef{8, "Aiko Shiro", "Frost Lotus", "Epic"}
	case 9:
		return fighterDef{9, "Shin Kurogane", "Shadow Fang", "Epic"}
	case 10:
		return fighterDef{10, "Sora Amakaze", "Heavenly Storm", "Legendary"}
	case 11:
		return fighterDef{11, "Renji Aozora", "Azure Phoenix", "Epic"}
	}
	panic("unknown fighter")
}

func unlockLevel(id int) int {
	switch {
	case id >= 1 && id <= 3:
		return 1
	case id >= 4 && id <= 6:
		return 5
	case id >= 7 && id <= 9:
		return 10
	case id == 10:
		return 20
	case id == 11:
		return 100
	}
	panic("unknown fighter")
}

// levelFor returns the level for a lifetime XP total. Level n to
// n+1 needs 20 XP, so reaching level L needs 20*(L-1) total.
func levelFor(total int64) int {
	return int(total/int64(xpPerLevel)) + 1
}

func milestoneReward(level int) int64 {
	switch level {
	case 20:
		return 10_000_000
	case 50:
		return 20_000_000
	case 70:
		return 30_000_000
	case 90:
		return 40_000_000
	case 100:
		return 50_000_000
	}
	panic("no milestone at this level")
}

func isMilestoneLevel(level int) bool {
	return level == 20 || level == 50 || level == 70 || level == 90 || level == 100
}

func findPlayer(user address) *playerState {
	return players[user.String()]
}

func mustPlayer(user address) *playerState {
	ps := findPlayer(user)
	if ps == nil {
		panic("not registered")
	}
	return ps
}

func addXP(ps *playerState, amount int64) {
	ps.xp += amount
	ps.level = levelFor(ps.xp)
}

// Register picks 1 of the 3 Common starters for free.
func Register(cur realm, starterID int) {
	runtime.AssertOriginCall()
	register(cur.Previous().Address(), starterID)
}

func register(user address, starterID int) {
	if starterID < 1 || starterID > 3 {
		panic("pick a starter fighter (1-3)")
	}
	if findPlayer(user) != nil {
		panic("already registered")
	}
	ps := &playerState{
		user:     user,
		level:    1,
		chips:    startChips,
		fighter:  starterID,
		unlocked: map[int]bool{1: true, 2: true, 3: true},
		claimed:  map[int]bool{},
	}
	players[user.String()] = ps
}

// SeedPot adds the sent GNOT to the milestone pot. Anyone may seed,
// the pot only ever pays milestones.
func SeedPot(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	seedPot(unsafe.OriginSend())
}

func seedPot(sent chain.Coins) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("seed with a positive ugnot payment")
	}
	milestonePot += sent[0].Amount
}

// ClaimMilestone claims a one-time GNOT reward for reaching a
// milestone level. Panics when the pot cannot cover the reward.
// Returns the reward in ugnot; the tx wrapper sends it.
func ClaimMilestone(cur realm, level int) {
	runtime.AssertOriginCall()
	amt := claimMilestone(cur.Previous().Address(), level)
	if amt > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(), cur.Previous().Address(), chain.Coins{{"ugnot", amt}})
	}
}

func claimMilestone(user address, level int) int64 {
	if !isMilestoneLevel(level) {
		panic("no milestone at this level")
	}
	ps := mustPlayer(user)
	if ps.level < level {
		panic("level too low for this milestone")
	}
	if ps.claimed[level] {
		panic("milestone already claimed")
	}
	reward := milestoneReward(level)
	if milestonePot < reward {
		panic("milestone pot is empty, try again later")
	}
	ps.claimed[level] = true
	milestonePot -= reward
	if level == 100 {
		ps.unlocked[11] = true
	}
	return reward
}

// UnlockFighter unlocks a fighter once the level threshold is met.
func UnlockFighter(cur realm, id int) {
	runtime.AssertOriginCall()
	unlockFighter(cur.Previous().Address(), id)
}

func unlockFighter(user address, id int) {
	if id < 1 || id > 11 {
		panic("unknown fighter")
	}
	ps := mustPlayer(user)
	if ps.level < unlockLevel(id) {
		panic("level too low to unlock this fighter")
	}
	ps.unlocked[id] = true
}

// SwitchFighter changes the active fighter. Free once unlocked.
func SwitchFighter(cur realm, id int) {
	runtime.AssertOriginCall()
	switchFighter(cur.Previous().Address(), id)
}

func switchFighter(user address, id int) {
	if id < 1 || id > 11 {
		panic("unknown fighter")
	}
	ps := mustPlayer(user)
	if !ps.unlocked[id] {
		panic("fighter not unlocked yet")
	}
	ps.fighter = id
}

// ---- Cards and deck ----

// cardRank returns 1 for Ace, 11 Jack, 12 Queen, 13 King.
func cardRank(card int) int {
	return card%13 + 1
}

func cardValue(card int) int {
	r := cardRank(card)
	if r == 1 {
		return 11
	}
	if r >= 11 {
		return 10
	}
	return r
}

// handValue returns the best total: highest total at or under 21,
// otherwise the lowest total over 21.
func handValue(cards []int) int {
	total := 0
	aces := 0
	for _, c := range cards {
		total += cardValue(c)
		if cardRank(c) == 1 {
			aces++
		}
	}
	for total > 21 && aces > 0 {
		total -= 10
		aces--
	}
	return total
}

func isBlackjack(cards []int) bool {
	return len(cards) == 2 && handValue(cards) == 21
}

// shuffleSeed mixes block height, an address and a game id into a
// shuffle seed. Demo-grade randomness, documented in the header.
func shuffleSeed(height int64, user address, id int) int64 {
	seed := height*7919 + int64(id)*104729 + 17
	s := user.String()
	for i := 0; i < len(s); i++ {
		seed = seed*31 + int64(s[i])
	}
	if seed < 0 {
		seed = -seed
	}
	return seed + 1
}

// shuffleDeck Fisher-Yates shuffles a fresh 52-card deck with a
// small LCG, so tests and chain runs agree on the same seed.
func shuffleDeck(seed int64) []int {
	deck := make([]int, 52)
	for i := range deck {
		deck[i] = i
	}
	state := seed % 2147483648
	if state <= 0 {
		state += 2147483647
	}
	for i := 51; i > 0; i-- {
		state = (state*1103515245 + 12345) % 2147483648
		j := int(state % int64(i+1))
		deck[i], deck[j] = deck[j], deck[i]
	}
	return deck
}

// ---- AI hand ----

type handState struct {
	id       int
	player   address
	deck     []int
	deckIdx  int
	pCards   []int
	dCards   []int
	bet      int
	doubled  bool
	status   string // active, finished
	result   string // win, blackjack, push, lose, dealerblackjack
}

var hands = map[string]*handState{}
var nextGame int

func findHand(user address) *handState {
	return hands[user.String()]
}

func validBet(bet int) bool {
	return bet == 10 || bet == 25 || bet == 50 || bet == 100
}

// StartGame opens a new AI hand. Broke players refill free to 1000
// chips first. Returns the game id.
func StartGame(cur realm, bet int) {
	runtime.AssertOriginCall()
	startGame(cur.Previous().Address(), bet, runtime.ChainHeight())
}

func startGame(user address, bet int, height int64) int {
	if !validBet(bet) {
		panic("bet must be 10, 25, 50 or 100 chips")
	}
	ps := mustPlayer(user)
	if h := findHand(user); h != nil && h.status == "active" {
		panic("finish your current hand first")
	}
	if ps.chips < 10 {
		// Broke, or below the smallest bet: refill free to 1000.
		ps.chips = startChips
	}
	if ps.chips < bet {
		panic("not enough chips for this bet")
	}
	ps.chips -= bet
	id := nextGame
	nextGame++
	deck := shuffleDeck(shuffleSeed(height, user, id))
	h := &handState{
		id:      id,
		player:  user,
		deck:    deck,
		deckIdx: 4,
		pCards:  []int{deck[0], deck[2]},
		dCards:  []int{deck[1], deck[3]},
		bet:     bet,
		status:  "active",
	}
	hands[user.String()] = h
	ps.hands++
	// Natural blackjacks resolve at the deal, no action needed.
	if isBlackjack(h.pCards) && isBlackjack(h.dCards) {
		finishHand(ps, h, "push")
	} else if isBlackjack(h.pCards) {
		finishHand(ps, h, "blackjack")
	} else if isBlackjack(h.dCards) {
		finishHand(ps, h, "dealerblackjack")
	}
	return id
}

// finishHand settles chips and XP exactly once, then marks the hand
// finished. Win pays 1:1, blackjack pays 3:2, push returns the bet.
func finishHand(ps *playerState, h *handState, result string) {
	if h.status != "active" {
		return
	}
	h.status = "finished"
	h.result = result
	switch result {
	case "win":
		ps.chips += h.bet * 2
		ps.aiWins++
		addXP(ps, 20)
	case "blackjack":
		ps.chips += h.bet + (h.bet*3)/2
		ps.aiWins++
		ps.blackjacks++
		addXP(ps, 30)
	case "push":
		ps.chips += h.bet
		ps.pushes++
		addXP(ps, 5)
	case "lose", "dealerblackjack":
		addXP(ps, 0)
	}
}

// dealerPlay draws the dealer up to 17, then settles the hand.
func dealerPlay(ps *playerState, h *handState) {
	for handValue(h.dCards) < 17 {
		h.dCards = append(h.dCards, h.deck[h.deckIdx])
		h.deckIdx++
	}
	pv := handValue(h.pCards)
	dv := handValue(h.dCards)
	if dv > 21 {
		finishHand(ps, h, "win")
	} else if pv > dv {
		finishHand(ps, h, "win")
	} else if pv < dv {
		finishHand(ps, h, "lose")
	} else {
		finishHand(ps, h, "push")
	}
}

// Hit draws one card. Bust loses at once, 21 stands automatically.
func Hit(cur realm) {
	runtime.AssertOriginCall()
	hit(cur.Previous().Address())
}

func hit(user address) {
	ps := mustPlayer(user)
	h := findHand(user)
	if h == nil || h.status != "active" {
		panic("no active hand")
	}
	h.pCards = append(h.pCards, h.deck[h.deckIdx])
	h.deckIdx++
	if handValue(h.pCards) > 21 {
		finishHand(ps, h, "lose")
		return
	}
	if handValue(h.pCards) == 21 {
		dealerPlay(ps, h)
	}
}

// Stand ends the player's turn and lets the dealer play.
func Stand(cur realm) {
	runtime.AssertOriginCall()
	stand(cur.Previous().Address())
}

func stand(user address) {
	ps := mustPlayer(user)
	h := findHand(user)
	if h == nil || h.status != "active" {
		panic("no active hand")
	}
	dealerPlay(ps, h)
}

// DoubleDown doubles the bet, draws exactly one card, then stands.
// Only on the first two cards, and only when the player can cover
// the extra bet.
func DoubleDown(cur realm) {
	runtime.AssertOriginCall()
	doubleDown(cur.Previous().Address())
}

func doubleDown(user address) {
	ps := mustPlayer(user)
	h := findHand(user)
	if h == nil || h.status != "active" {
		panic("no active hand")
	}
	if len(h.pCards) != 2 {
		panic("double down only on your first two cards")
	}
	if h.doubled {
		panic("already doubled")
	}
	if ps.chips < h.bet {
		panic("not enough chips to double")
	}
	ps.chips -= h.bet
	h.bet *= 2
	h.doubled = true
	h.pCards = append(h.pCards, h.deck[h.deckIdx])
	h.deckIdx++
	if handValue(h.pCards) > 21 {
		finishHand(ps, h, "lose")
		return
	}
	dealerPlay(ps, h)
}

// ---- PvP ----

type pvpMatch struct {
	id        int
	p1        address
	p2        address
	tier      int64 // ugnot staked per player: 1, 5 or 10 GNOT
	pot       int64 // 2 x tier
	status    string // active, finished
	winner    address
	turn      address
	deck      []int
	deckIdx   int
	p1Cards   []int
	p2Cards   []int
	dCards    []int
	p1Done    bool
	p2Done    bool
	deadline  int64
	paid      bool
}

var matches = map[string]*pvpMatch{}
var nextMatch int
var queue1 []address
var queue5 []address
var queue10 []address

func tierStake(tier int64) int64 {
	switch tier {
	case 1:
		return 1_000_000
	case 5:
		return 5_000_000
	case 10:
		return 10_000_000
	}
	panic("tier must be 1, 5 or 10 GNOT")
}

func queueFor(tier int64) *[]address {
	switch tier {
	case 1:
		return &queue1
	case 5:
		return &queue5
	case 10:
		return &queue10
	}
	panic("tier must be 1, 5 or 10 GNOT")
}

func inQueue(user address) bool {
	for _, q := range queue1 {
		if q == user {
			return true
		}
	}
	for _, q := range queue5 {
		if q == user {
			return true
		}
	}
	for _, q := range queue10 {
		if q == user {
			return true
		}
	}
	return false
}

func activeMatchFor(user address) *pvpMatch {
	for _, m := range matches {
		if m.status == "active" && (m.p1 == user || m.p2 == user) {
			return m
		}
	}
	return nil
}

func findMatch(id int) *pvpMatch {
	return matches[strconv.Itoa(id)]
}

func mustMatch(id int) *pvpMatch {
	m := findMatch(id)
	if m == nil {
		panic("no such match")
	}
	return m
}

// JoinQueue joins the Quick Match queue for one tier, staking the
// tier amount in GNOT, sent with the call. When a second player
// joins the same tier, the two are matched at once and the match
// starts. Returns the match id when matched, -1 while waiting.
// The tx wrapper sends the stake only when the caller actually
// joins; a match start needs no extra payment.
func JoinQueue(cur realm, tier int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	joinQueue(cur.Previous().Address(), tier, unsafe.OriginSend(), runtime.ChainHeight())
}

func joinQueue(user address, tier int64, sent chain.Coins, height int64) int {
	stake := tierStake(tier)
	mustExactPayment(sent, stake)
	mustPlayer(user)
	if inQueue(user) {
		panic("already in queue")
	}
	if activeMatchFor(user) != nil {
		panic("already in a pvp match")
	}
	q := queueFor(tier)
	if len(*q) > 0 {
		foe := (*q)[0]
		*q = (*q)[1:]
		return startMatch(foe, user, tier, height)
	}
	*q = append(*q, user)
	return -1
}

// LeaveQueue steps out of the queue. Returns the stake to refund;
// the tx wrapper sends it back.
func LeaveQueue(cur realm) {
	runtime.AssertOriginCall()
	amt, tier := leaveQueue(cur.Previous().Address())
	_ = tier
	if amt > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(), cur.Previous().Address(), chain.Coins{{"ugnot", amt}})
	}
}

func leaveQueue(user address) (int64, int64) {
	for _, tier := range []int64{1, 5, 10} {
		q := queueFor(tier)
		for i, a := range *q {
			if a == user {
				*q = append((*q)[:i], (*q)[i+1:]...)
				return tierStake(tier), tier
			}
		}
	}
	panic("not in queue")
}

// startMatch opens a PvP match from one shared shuffled deck. Deal
// order: p1, p2, dealer, p1, p2, dealer hole. P1 acts first.
func startMatch(p1, p2 address, tier int64, height int64) int {
	id := nextMatch
	nextMatch++
	seed := shuffleSeed(height, p1, id) + shuffleSeed(height, p2, id+1000)
	deck := shuffleDeck(seed)
	m := &pvpMatch{
		id:       id,
		p1:       p1,
		p2:       p2,
		tier:     tier,
		pot:      tierStake(tier) * 2,
		status:   "active",
		turn:     p1,
		deck:     deck,
		deckIdx:  6,
		p1Cards:  []int{deck[0], deck[3]},
		p2Cards:  []int{deck[1], deck[4]},
		dCards:   []int{deck[2], deck[5]},
		deadline: height + pvpTimeout,
	}
	matches[strconv.Itoa(id)] = m
	return id
}

// pvpPayouts computes the payout list for a finished match. Winner
// takes 90% of the pot, builder takes 10%. Tie refunds both stakes
// in full, no fee. Empty winner means tie.
func pvpPayouts(m *pvpMatch) []payout {
	if m.winner == address("") {
		return []payout{{m.p1, tierStake(m.tier)}, {m.p2, tierStake(m.tier)}}
	}
	fee := m.pot * builderFeePct / 100
	return []payout{{m.winner, m.pot - fee}, {builderAddr, fee}}
}

type payout struct {
	to  address
	amt int64
}

func sendPayouts(cur realm, list []payout) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, p := range list {
		if p.amt > 0 {
			b.SendCoins(cur.Address(), p.to, chain.Coins{{"ugnot", p.amt}})
		}
	}
}

// finishMatch records the result exactly once, awards BJ XP, and
// returns the payout list for the tx wrapper to send.
func finishMatch(m *pvpMatch, winner address) []payout {
	if m.status != "active" {
		return nil
	}
	m.status = "finished"
	m.winner = winner
	m.paid = true
	if winner == address("") {
		addXP(mustPlayer(m.p1), 10)
		addXP(mustPlayer(m.p2), 10)
	} else {
		var loser address
		if winner == m.p1 {
			loser = m.p2
		} else {
			loser = m.p1
		}
		wps := mustPlayer(winner)
		lps := mustPlayer(loser)
		wps.pvpWins++
		lps.pvpLosses++
		addXP(wps, 40)
		addXP(lps, 10)
	}
	return pvpPayouts(m)
}

// dealerPlayPvP draws the dealer up to 17, then settles the match
// by comparing each finished hand with the dealer.
func dealerPlayPvP(m *pvpMatch) []payout {
	for handValue(m.dCards) < 17 {
		m.dCards = append(m.dCards, m.deck[m.deckIdx])
		m.deckIdx++
	}
	score := func(cards []int) int {
		v := handValue(cards)
		if v > 21 {
			return 0
		}
		return v
	}
	dv := score(m.dCards)
	s1 := score(m.p1Cards)
	s2 := score(m.p2Cards)
	// A busted hand scores 0, a standing hand scores its total.
	// The dealer busting still leaves both hands standing on their
	// own totals, so the better hand wins.
	_ = dv
	if s1 > s2 {
		return finishMatch(m, m.p1)
	}
	if s2 > s1 {
		return finishMatch(m, m.p2)
	}
	return finishMatch(m, address(""))
}

// PvPHit draws one card for the caller in a PvP match.
func PvPHit(cur realm, id int) {
	runtime.AssertOriginCall()
	p := pvpHit(cur.Previous().Address(), id)
	sendPayouts(cur, p)
}

func pvpHit(user address, id int) []payout {
	m := mustMatch(id)
	if m.status != "active" {
		panic("match not active")
	}
	if m.turn != user {
		panic("not your turn")
	}
	if user == m.p1 {
		m.p1Cards = append(m.p1Cards, m.deck[m.deckIdx])
		m.deckIdx++
		if handValue(m.p1Cards) > 21 {
			m.p1Done = true
			m.turn = m.p2
			return nil
		}
		if handValue(m.p1Cards) == 21 {
			m.p1Done = true
			m.turn = m.p2
			return nil
		}
		return nil
	}
	m.p2Cards = append(m.p2Cards, m.deck[m.deckIdx])
	m.deckIdx++
	if handValue(m.p2Cards) > 21 {
		m.p2Done = true
		return dealerPlayPvP(m)
	}
	if handValue(m.p2Cards) == 21 {
		m.p2Done = true
		return dealerPlayPvP(m)
	}
	return nil
}

// PvPStand ends the caller's turn in a PvP match. When the second
// player stands, the dealer plays and the match settles.
func PvPStand(cur realm, id int) {
	runtime.AssertOriginCall()
	p := pvpStand(cur.Previous().Address(), id)
	sendPayouts(cur, p)
}

func pvpStand(user address, id int) []payout {
	m := mustMatch(id)
	if m.status != "active" {
		panic("match not active")
	}
	if m.turn != user {
		panic("not your turn")
	}
	if user == m.p1 {
		m.p1Done = true
		m.turn = m.p2
		return nil
	}
	m.p2Done = true
	return dealerPlayPvP(m)
}

// ClaimTimeout ends a stalled PvP match after the 600 block window.
// The player who has not finished their hand forfeits, the other
// player wins the pot. Anyone may call it.
func ClaimTimeout(cur realm, id int) {
	runtime.AssertOriginCall()
	p := claimTimeout(id, runtime.ChainHeight())
	sendPayouts(cur, p)
}

func claimTimeout(id int, height int64) []payout {
	m := mustMatch(id)
	if m.status != "active" {
		panic("match not active")
	}
	if height < m.deadline {
		panic("timeout has not passed yet")
	}
	if !m.p1Done {
		return finishMatch(m, m.p2)
	}
	if !m.p2Done {
		return finishMatch(m, m.p1)
	}
	panic("both hands are done, match should have settled")
}

func mustExactPayment(sent chain.Coins, want int64) {
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != want {
		panic("payment must be exactly the tier stake in ugnot")
	}
}

// Leaderboard returns players sorted by lifetime BJ XP, best first.
func Leaderboard() []*playerState {
	out := []*playerState{}
	for _, ps := range players {
		out = append(out, ps)
	}
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if out[j].xp > out[i].xp {
				out[i], out[j] = out[j], out[i]
			}
		}
	}
	if len(out) > 10 {
		out = out[:10]
	}
	return out
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func cardsToString(cards []int) string {
	parts := []string{}
	for _, c := range cards {
		parts = append(parts, strconv.Itoa(c))
	}
	return strings.Join(parts, ",")
}

// Render serves the read views. Player views take the address as a
// path suffix. "leaderboard", "pot" and "queue" are global.
func Render(path string) string {
	if path == "leaderboard" {
		out := ""
		for _, p := range Leaderboard() {
			out += "LEADER " + p.user.String() + " " + strconv.Itoa(int(p.xp)) + " " + strconv.Itoa(p.level) + " " + strconv.Itoa(p.pvpWins) + "\n"
		}
		return out
	}
	if path == "pot" {
		return "POT " + strconv.FormatInt(milestonePot, 10) + "\n"
	}
	if path == "queue" {
		out := ""
		for _, tier := range []int64{1, 5, 10} {
			q := queueFor(tier)
			for _, a := range *q {
				out += "QUEUE " + strconv.FormatInt(tier, 10) + " " + a.String() + "\n"
			}
		}
		if out == "" {
			return "QUEUE empty\n"
		}
		return out
	}
	if path == "" {
		return "# BLACKJACK DOJO\n\nBlackjack on Gno.land. Your fighter sits at the table. AI mode is free chips: bet 10, 25, 50 or 100, win pays 1:1, blackjack pays 3:2, dealer stands on 17. PvP Quick Match stakes 1, 5 or 10 testnet GNOT, winner takes 90% of the pot, builder takes 10%, tie refunds both stakes. Milestones pay GNOT from the builder-seeded pot at levels 20, 50, 70, 90 and 100. Player summary: Render(\"<your address>\"). Hand: Render(\"hand/<your address>\"). Fighters: Render(\"fighters/<your address>\"). Milestones: Render(\"milestones/<your address>\"). Match: Render(\"match/<id>\"). Leaderboard: Render(\"leaderboard\").\n"
	}
	parts := strings.Split(path, "/")
	kind := parts[0]
	addrStr := ""
	if len(parts) > 1 {
		addrStr = parts[1]
	} else if kind != "fighters" && kind != "hand" && kind != "milestones" && kind != "match" {
		addrStr = kind
		kind = ""
	}
	if kind == "" {
		return renderPlayer(address(addrStr))
	}
	if kind == "fighters" {
		ps := findPlayer(address(addrStr))
		out := ""
		for id := 1; id <= 11; id++ {
			d := fighterDefByID(id)
			unlocked := 0
			if ps != nil && ps.unlocked[id] {
				unlocked = 1
			}
			out += "FIGHTER " + strconv.Itoa(id) + " " + d.name + " " + d.rarity + " " + strconv.Itoa(unlocked) + "\n"
		}
		return out
	}
	if kind == "hand" {
		h := findHand(address(addrStr))
		if h == nil {
			return "HAND none\n"
		}
		return "HAND " + strconv.Itoa(h.id) + " " + h.status + " " + strconv.Itoa(h.bet) + " " + cardsToString(h.pCards) + " " + cardsToString(h.dCards) + " " + strconv.Itoa(handValue(h.pCards)) + " " + strconv.Itoa(handValue(h.dCards)) + " " + h.result + "\n"
	}
	if kind == "milestones" {
		ps := findPlayer(address(addrStr))
		out := "POT " + strconv.FormatInt(milestonePot, 10) + "\n"
		for _, lvl := range []int{20, 50, 70, 90, 100} {
			claimed := 0
			eligible := 0
			if ps != nil {
				if ps.claimed[lvl] {
					claimed = 1
				}
				if ps.level >= lvl {
					eligible = 1
				}
			}
			out += "MILESTONE " + strconv.Itoa(lvl) + " " + strconv.FormatInt(milestoneReward(lvl), 10) + " " + strconv.Itoa(claimed) + " " + strconv.Itoa(eligible) + "\n"
		}
		return out
	}
	if kind == "mymatch" {
		m := activeMatchFor(address(addrStr))
		if m == nil {
			return "MATCH none\n"
		}
		winner := "none"
		if m.winner != address("") {
			winner = m.winner.String()
		}
		return "MATCH " + strconv.Itoa(m.id) + " " + m.p1.String() + " " + m.p2.String() + " " + strconv.FormatInt(m.tier, 10) + " " + strconv.FormatInt(m.pot, 10) + " " + m.status + " " + winner + " " + m.turn.String() + " " + cardsToString(m.p1Cards) + " " + cardsToString(m.p2Cards) + " " + cardsToString(m.dCards) + " " + strconv.FormatInt(m.deadline, 10) + " " + strconv.Itoa(boolToInt(m.p1Done)) + " " + strconv.Itoa(boolToInt(m.p2Done)) + "\n"
	}
	if kind == "match" {
		m := findMatch(0)
		if len(parts) > 1 {
			n, err := strconv.Atoi(parts[1])
			if err == nil {
				m = findMatch(n)
			}
		}
		if m == nil {
			return "MATCH none\n"
		}
		winner := "none"
		if m.winner != address("") {
			winner = m.winner.String()
		}
		return "MATCH " + strconv.Itoa(m.id) + " " + m.p1.String() + " " + m.p2.String() + " " + strconv.FormatInt(m.tier, 10) + " " + strconv.FormatInt(m.pot, 10) + " " + m.status + " " + winner + " " + m.turn.String() + " " + cardsToString(m.p1Cards) + " " + cardsToString(m.p2Cards) + " " + cardsToString(m.dCards) + " " + strconv.FormatInt(m.deadline, 10) + " " + strconv.Itoa(boolToInt(m.p1Done)) + " " + strconv.Itoa(boolToInt(m.p2Done)) + "\n"
	}
	return ""
}

func renderPlayer(user address) string {
	ps := findPlayer(user)
	if ps == nil {
		return "PLAYER " + user.String() + "\nLEVEL 0\nXP 0\nCHIPS 0\nFIGHTER 0\nHANDS 0\nAIWINS 0\nBLACKJACKS 0\nPUSHES 0\nPVPWINS 0\nPVPLOSSES 0\n"
	}
	out := "PLAYER " + ps.user.String() + "\n"
	out += "LEVEL " + strconv.Itoa(ps.level) + "\n"
	out += "XP " + strconv.Itoa(int(ps.xp)) + "\n"
	out += "CHIPS " + strconv.Itoa(ps.chips) + "\n"
	out += "FIGHTER " + strconv.Itoa(ps.fighter) + "\n"
	out += "HANDS " + strconv.Itoa(ps.hands) + "\n"
	out += "AIWINS " + strconv.Itoa(ps.aiWins) + "\n"
	out += "BLACKJACKS " + strconv.Itoa(ps.blackjacks) + "\n"
	out += "PUSHES " + strconv.Itoa(ps.pushes) + "\n"
	out += "PVPWINS " + strconv.Itoa(ps.pvpWins) + "\n"
	out += "PVPLOSSES " + strconv.Itoa(ps.pvpLosses) + "\n"
	return out
}
