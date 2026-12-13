package tavern

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/fairness"
)

// Blackjack ("Twenty-One"), European No Hole Card, infinite deck.
//
// Hidden information is impossible on-chain, so cards are revealed one at a
// time from a hash chain the house committed to before the hand:
//
//	the house picks s_N and publishes s_0 = sha256^N(s_N) (CommitChains);
//	card k of the hand reveals s_k, and the realm checks sha256(s_k) == s_{k-1};
//	the card is fairness.Derive(s_k, handID, player, clientSeed, 52).
//
// The house knows the future cards but makes no decisions: the dealer
// follows fixed rules (draws to 16, stands on all 17s). The player cannot
// see future cards: s_{k+1} cannot be computed from s_k.
//
// Flow (phases):
//
//	StartHand  -> "deal"   house reveals 3 cards (player, dealer, player)
//	           -> "player" Hit -> "hit" (house reveals 1) | Stand | Double -> "hit"
//	           -> "dealer" house reveals the dealer's cards until 17+
//	           -> "settled"
//
// Timeouts: if the house does not reveal within BJRevealTimeout blocks the
// player claims the hand's maximum payout; if the player does not act within
// BJPlayerTimeout blocks anyone can ForceStand (the croupier does it).
//
// Storage: like rounds, hands live in a ring of HandSlots reusable Hand
// objects and the committed chains in a fixed ring of BJMaxPool slots, so
// that once warmed up neither the house nor the players lock new storage
// (on mainnet storage deposits are never refunded).

const (
	BJMinBet        int64 = 1
	BJMaxBet        int64 = 200
	BJChainLength         = 24 // links per committed chain: more than any hand needs
	BJMaxPool             = 16 // committed chains waiting for a hand
	BJRevealTimeout int64 = 100
	BJPlayerTimeout int64 = 200
	HandSlots             = 32 // hands kept on-chain; older ones are overwritten
	BJHistory             = 6   // hands kept per player
	bjMaxMultiplier int64 = 4   // a doubled win returns 4x the original bet
)

// Hand phases.
const (
	BJDeal    = "deal"    // waiting for the house: 3 initial cards
	BJPlayer  = "player"  // waiting for the player: hit, stand or double
	BJHit     = "hit"     // waiting for the house: 1 card for the player
	BJDealer  = "dealer"  // waiting for the house: the dealer's cards
	BJSettled = "settled" // paid
	BJTimeout = "timedout"
)

type Hand struct {
	ID         uint64
	Player     address
	ClientSeed string
	Bet        int64 // current stake (doubled after Double)
	Doubled    bool
	ChainID    uint64
	Anchor     string   // hex s_0 committed by the house
	Links      []string // hex s_1.. revealed so far, in order
	PCards     []int    // player's cards, 0..51 (rank = c%13, 0 = ace)
	DCards     []int    // dealer's cards
	Phase      string
	Since      int64  // height at which the current wait started
	Outcome    string // blackjack, win, push, lose, bust, timeout
	Payout     int64
	MaxPayout  int64 // reserved in the bank while the hand is open
}

var (
	// Committed chains: a fixed ring, oldest at bjPoolHead.
	bjPoolIDs     = make([]uint64, BJMaxPool)
	bjPoolAnchors = make([]string, BJMaxPool)
	bjPoolHead    int
	bjPoolLen     int
	bjNextChainID uint64 = 1 // next chain ID the house must commit

	handRing     = make([]*Hand, HandSlots) // slot id % HandSlots, reused in place
	bjNextHandID uint64 = 1
	bjActiveCount           int // hands not yet settled
	bjStats                 = map[string]int64{}
)

// CommitChains adds committed chain anchors to the pool, house only.
// anchorsHex is a comma-separated list of 64-char hex s_0 values; they get
// consecutive chain IDs starting at the next expected one.
func CommitChains(cur realm, anchorsHex string) uint64 {
	assertHouse(cur)
	parts := strings.Split(anchorsHex, ",")
	if bjPoolLen+len(parts) > BJMaxPool {
		panic("pool full")
	}
	for _, a := range parts {
		if _, err := fairness.ParseHex32(a); err != nil {
			panic("invalid anchor: " + err.Error())
		}
		i := (bjPoolHead + bjPoolLen) % BJMaxPool
		bjPoolIDs[i] = bjNextChainID
		bjPoolAnchors[i] = strings.ToLower(a)
		bjPoolLen++
		bjNextChainID++
	}
	chain.Emit("ChainsCommitted", "count", strconv.Itoa(len(parts)), "next", strconv.FormatUint(bjNextChainID, 10))
	return bjNextChainID
}

// StartHand bets on a new hand. clientSeed is the player's own seed.
func StartHand(cur realm, clientSeed string, bet int64) uint64 {
	caller := callerOf(cur)
	validateClientSeed(clientSeed)
	if bet < BJMinBet || bet > BJMaxBet {
		panic("bet must be between " + strconv.FormatInt(BJMinBet, 10) + " and " + strconv.FormatInt(BJMaxBet, 10))
	}
	if p0 := getPlayer(caller); p0 != nil && p0.ActiveHand != 0 {
		panic("you already have a hand in play")
	}
	if bjPoolLen == 0 {
		panic("the dealer is shuffling: no committed chain available, try again in a moment")
	}
	p := getPlayer(caller)
	if p == nil || p.Balance < bet {
		panic("insufficient chips: use Faucet")
	}
	maxPayout := bet * bjMaxMultiplier
	if bank+bet < reserved+maxPayout {
		panic("the bank cannot cover this bet right now")
	}

	id := bjNextHandID
	slot := int(id % HandSlots)
	h := handRing[slot]
	if h == nil {
		h = &Hand{}
		handRing[slot] = h
	} else {
		releaseHand(h)
	}

	chainID, anchor := bjPoolIDs[bjPoolHead], bjPoolAnchors[bjPoolHead]
	bjPoolHead = (bjPoolHead + 1) % BJMaxPool
	bjPoolLen--
	p.Balance -= bet
	bank += bet
	reserved += maxPayout
	totalStaked += bet

	bjNextHandID++
	// Rewrite the reused object field by field; the slices keep their
	// backing arrays, so appending cards reuses storage too.
	h.ID = id
	h.Player = caller
	h.ClientSeed = clientSeed
	h.Bet = bet
	h.Doubled = false
	h.ChainID = chainID
	h.Anchor = anchor
	h.Links = h.Links[:0]
	h.PCards = h.PCards[:0]
	h.DCards = h.DCards[:0]
	h.Phase = BJDeal
	h.Since = runtime.ChainHeight()
	h.Outcome = ""
	h.Payout = 0
	h.MaxPayout = maxPayout
	p.ActiveHand = id
	p.addHand(id)
	bjActiveCount++
	chain.Emit("HandStarted", "hand", strconv.FormatUint(id, 10), "player", caller.String(), "bet", strconv.FormatInt(bet, 10))
	return id
}

// Hit asks for one more card.
func Hit(cur realm, handID uint64) {
	h := playerHand(cur, handID)
	h.Phase = BJHit
	h.Since = runtime.ChainHeight()
}

// Stand ends the player's turn.
func Stand(cur realm, handID uint64) {
	h := playerHand(cur, handID)
	h.Phase = BJDealer
	h.Since = runtime.ChainHeight()
}

// Double doubles the bet on the first two cards, takes exactly one more
// card and stands.
func Double(cur realm, handID uint64) {
	h := playerHand(cur, handID)
	if len(h.PCards) != 2 {
		panic("you can only double on your first two cards")
	}
	p := getPlayer(h.Player)
	if p.Balance < h.Bet {
		panic("insufficient chips to double")
	}
	p.Balance -= h.Bet
	bank += h.Bet
	totalStaked += h.Bet
	h.Bet *= 2
	h.Doubled = true
	h.Phase = BJHit
	h.Since = runtime.ChainHeight()
}

// ForceStand stands for a player who did not act within BJPlayerTimeout
// blocks, so the hand can finish. Anyone can call it.
func ForceStand(cur realm, handID uint64) {
	_ = callerOf(cur)
	h := mustHand(handID)
	if h.Phase != BJPlayer {
		panic("the hand is not waiting for the player")
	}
	if runtime.ChainHeight() <= h.Since+BJPlayerTimeout {
		panic("the player still has time")
	}
	h.Phase = BJDealer
	h.Since = runtime.ChainHeight()
}

// RevealCards reveals the next links of a hand's chain, house only.
// seedsHex is a comma-separated list of 64-char hex links, in order. The
// number must be exactly what the phase needs: 3 to deal, 1 for a hit, and
// for the dealer as many as the dealer draws.
func RevealCards(cur realm, handID uint64, seedsHex string) {
	assertHouse(cur)
	h := mustHand(handID)
	if runtime.ChainHeight() > h.Since+BJRevealTimeout {
		panic("too late: the player can claim the timeout")
	}
	if h.Phase != BJDeal && h.Phase != BJHit && h.Phase != BJDealer {
		panic("the hand is not waiting for cards")
	}

	// 1. Verify every link and derive every card, without touching the hand.
	links, cards := h.verifyLinks(strings.Split(seedsHex, ","))
	i := 0
	next := func() int {
		if i >= len(cards) {
			panic("not enough cards revealed")
		}
		i++
		return cards[i-1]
	}

	// 2. Play the phase on copies.
	pc := append([]int{}, h.PCards...)
	dc := append([]int{}, h.DCards...)
	phase, settle := h.Phase, false
	switch h.Phase {
	case BJDeal:
		pc = append(pc, next())
		dc = append(dc, next())
		pc = append(pc, next())
		if isNatural(pc) {
			phase = BJDealer // only the dealer's second card is needed
		} else {
			phase = BJPlayer
		}
	case BJHit:
		pc = append(pc, next())
		total, _ := HandValue(pc)
		switch {
		case total > 21:
			settle = true
		case total == 21 || h.Doubled:
			phase = BJDealer
		default:
			phase = BJPlayer
		}
	case BJDealer:
		if isNatural(pc) {
			dc = append(dc, next())
		} else {
			for DealerDraws(dc) {
				dc = append(dc, next())
			}
		}
		settle = true
	}
	if i != len(cards) {
		panic("too many cards revealed")
	}

	// 3. Commit.
	// Append only the new cards: the slices keep (and reuse) their storage.
	h.Links = append(h.Links, links...)
	h.PCards = append(h.PCards, pc[len(h.PCards):]...)
	h.DCards = append(h.DCards, dc[len(h.DCards):]...)
	h.Phase = phase
	h.Since = runtime.ChainHeight()
	if settle {
		h.settle()
	}
}

// verifyLinks checks that each link hashes to the previous one (starting
// from the last revealed link, or the anchor) and derives its card.
func (h *Hand) verifyLinks(seeds []string) ([]string, []int) {
	if len(h.Links)+len(seeds) > BJChainLength {
		panic("chain exhausted")
	}
	prevHex := h.Anchor
	if len(h.Links) > 0 {
		prevHex = h.Links[len(h.Links)-1]
	}
	prev, _ := fairness.ParseHex32(prevHex)
	links := make([]string, len(seeds))
	cards := make([]int, len(seeds))
	for i, sh := range seeds {
		link, err := fairness.ParseHex32(sh)
		if err != nil {
			panic("invalid link: " + err.Error())
		}
		if !fairness.VerifyChainLink(link[:], prev) {
			panic("link does not match the committed chain")
		}
		links[i] = fairness.Hex(link[:])
		cards[i] = int(fairness.Derive(link[:], h.ID, h.Player.String(), h.ClientSeed, 52))
		prev = link
	}
	return links, cards
}

// ClaimBJTimeout pays the hand's maximum payout when the house did not
// reveal in time.
func ClaimBJTimeout(cur realm, handID uint64) int64 {
	caller := callerOf(cur)
	h := mustHand(handID)
	if h.Player != caller {
		panic("not your hand")
	}
	if h.Phase != BJDeal && h.Phase != BJHit && h.Phase != BJDealer {
		panic("the hand is not waiting for the house")
	}
	if runtime.ChainHeight() <= h.Since+BJRevealTimeout {
		panic("the house still has time")
	}
	h.Outcome = "timeout"
	h.Phase = BJTimeout
	h.payOut(h.MaxPayout)
	return h.MaxPayout
}

func (h *Hand) settle() {
	p, _ := HandValue(h.PCards)
	d, _ := HandValue(h.DCards)
	base := h.Bet
	var pay int64
	switch {
	case p > 21:
		h.Outcome = "bust"
	case isNatural(h.PCards) && isNatural(h.DCards):
		h.Outcome, pay = "push", base
	case isNatural(h.PCards):
		h.Outcome, pay = "blackjack", base+base*3/2
	case isNatural(h.DCards):
		h.Outcome = "lose"
	case d > 21 || p > d:
		h.Outcome, pay = "win", 2*base
	case p == d:
		h.Outcome, pay = "push", base
	default:
		h.Outcome = "lose"
	}
	h.Phase = BJSettled
	h.payOut(pay)
	bjStats[h.Outcome]++
}

func (h *Hand) payOut(amount int64) {
	bank -= amount
	reserved -= h.MaxPayout
	totalPaid += amount
	getOrCreatePlayer(h.Player).Balance += amount
	h.Payout = amount
	if p := getPlayer(h.Player); p != nil && p.ActiveHand == h.ID {
		p.ActiveHand = 0
	}
	bjActiveCount--
	chain.Emit("HandSettled",
		"hand", strconv.FormatUint(h.ID, 10),
		"player", h.Player.String(),
		"outcome", h.Outcome,
		"payout", strconv.FormatInt(amount, 10))
}

// HandValue returns the best total of a hand and whether it is soft (an ace
// counted as 11).
func HandValue(cards []int) (int, bool) {
	total, aces := 0, 0
	for _, c := range cards {
		r := c % 13
		switch {
		case r == 0:
			aces++
			total += 1
		case r >= 9:
			total += 10
		default:
			total += r + 1
		}
	}
	soft := false
	if aces > 0 && total+10 <= 21 {
		total += 10
		soft = true
	}
	return total, soft
}

// DealerDraws reports whether the dealer must take another card: below 17,
// standing on every 17 (soft or hard).
func DealerDraws(cards []int) bool {
	total, _ := HandValue(cards)
	return total < 17
}

func isNatural(cards []int) bool {
	total, _ := HandValue(cards)
	return len(cards) == 2 && total == 21
}

// CardName returns "A♠", "10♥", "K♦"… for a card 0..51.
func CardName(c int) string {
	ranks := []string{"A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"}
	suits := []string{"♠", "♥", "♦", "♣"}
	return ranks[c%13] + suits[c/13]
}

func playerHand(cur realm, handID uint64) *Hand {
	caller := callerOf(cur)
	h := mustHand(handID)
	if h.Player != caller {
		panic("not your hand")
	}
	if h.Phase != BJPlayer {
		panic("it is not your turn in this hand")
	}
	return h
}

// getHand returns hand id if it is still in the ring.
func getHand(id uint64) *Hand {
	if id == 0 {
		return nil
	}
	h := handRing[int(id%HandSlots)]
	if h == nil || h.ID != id {
		return nil
	}
	return h
}

func mustHand(id uint64) *Hand {
	h := getHand(id)
	if h == nil {
		panic("unknown hand " + strconv.FormatUint(id, 10))
	}
	return h
}

// releaseHand runs before a ring slot is reused. A hand HandSlots hands
// old is normally finished. If not, it is closed in the player's favour:
// waiting for the house past the timeout it pays the maximum (as
// ClaimBJTimeout would); abandoned by the player (the croupier force-stands
// those, so this only happens if the croupier was down) the bet is returned.
func releaseHand(h *Hand) {
	switch h.Phase {
	case BJSettled, BJTimeout, "":
		return
	case BJPlayer:
		h.Outcome = "void"
		h.Phase = BJSettled
		h.payOut(h.Bet)
	default:
		if runtime.ChainHeight() <= h.Since+BJRevealTimeout {
			panic("the table is full: try again in a moment")
		}
		h.Outcome = "timeout"
		h.Phase = BJTimeout
		h.payOut(h.MaxPayout)
	}
}
