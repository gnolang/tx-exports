// Package buyround implements "Buy a Round" — a communal tavern pot on
// Gno.land (Onyx testnet, Gno v1.8 API).
//
// Anyone can buy a round for the whole tavern by sending GNOT into the
// pot. While the pot holds at least one cup's worth, anyone else can
// claim one cup (a fixed 1 GNOT payout) — once per address per round.
// When the pot runs dry, the next sponsor opens a new round. Sponsors
// are remembered on a lifetime hall of fame.
//
// API (exported, called via `gnokey maketx call`):
//
//	BuyRound(message)  — payable: attach GNOT with -send (>= 1 GNOT)
//	ClaimCup()         — claim one cup from the current round's pot
//	Render(path)       — gnoweb page: "" = tavern front, "history" = past rounds
//
// Anti-abuse design:
//   - One cup per address per round (no draining the pot solo).
//   - A sponsor of the current round cannot claim its first cup
//     (no buying a round and immediately drinking it yourself).
//   - Money functions require a direct user call (IsUserCall) paired
//     with an unsafe.OriginSend() envelope check, per the Gno security
//     guide: an intermediate realm cannot fake a payment.
//   - Payouts use a BankerTypeRealmSend banker out of the realm's own
//     balance, and the realm balance is checked before paying.
package buyround

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
)

// Realm path (gnoweb absolute link base).
const gRealmPath = "/r/g1fg9cnylkaghm36n687qaa96j98apwl49yw3ed5/buyround"

// Denom is the native token denomination (micro-GNOT).
const Denom = "ugnot"

// CupPrice is the price of one cup: 1 GNOT.
const CupPrice int64 = 1000000

// MaxMessageLen bounds a sponsor's shout stored on-chain.
const MaxMessageLen = 140

// Sponsor is one contribution to a round.
type Sponsor struct {
	Addr    address
	Amount  int64 // ugnot contributed to this round
	Message string
	At      int64 // unix time
}

// Round is one pot: from the first sponsor's coin until the pot can no
// longer serve a full cup.
type Round struct {
	ID          int
	Sponsors    []Sponsor
	Pot         int64 // ugnot still in the pot
	CupsClaimed int
	ClaimedBy   map[address]bool
	StartedAt   int64 // unix time
}

// Claim records one served cup (for the "recently served" feed).
type Claim struct {
	RoundID int
	Claimer address
	At      int64 // unix time
}

// State.
var (
	rounds           []Round
	hallOfFame       = make(map[address]int64) // lifetime ugnot sponsored
	hallOrder        []address                 // hallOfFame addrs, best first
	totalCupsServed  int
	totalRounds      int
	recentClaims     []Claim // newest first, capped
)

const maxRecentClaims = 20

// --- internal state machine (kept free of chain-context reads so the
// --- logic is unit-testable; exported wrappers below feed it) ---

// currentRound returns the open round, or nil if the pot cannot serve a
// full cup right now.
func currentRound() *Round {
	if len(rounds) == 0 {
		return nil
	}
	r := &rounds[len(rounds)-1]
	if r.Pot < CupPrice {
		return nil
	}
	return r
}

func isSponsor(r *Round, who address) bool {
	for _, s := range r.Sponsors {
		if s.Addr == who {
			return true
		}
	}
	return false
}

// applyBuyRound records a sponsorship of `sent` ugnot by `caller`.
// If no round is open it starts a new one (carrying any dust left in
// the previous pot); otherwise the caller co-sponsors the open round.
func applyBuyRound(caller address, sent int64, message string) (int, error) {
	if sent < CupPrice {
		return 0, errors.New("a round costs at least 1 GNOT (one cup)")
	}
	if len([]rune(message)) > MaxMessageLen {
		return 0, errors.New("message too long (max 140 characters)")
	}

	now := time.Now().Unix()
	r := currentRound()
	if r == nil {
		carry := int64(0)
		if len(rounds) > 0 {
			carry = rounds[len(rounds)-1].Pot
		}
		rounds = append(rounds, Round{
			ID:        len(rounds) + 1,
			Pot:       carry,
			ClaimedBy: make(map[address]bool),
			StartedAt: now,
		})
		totalRounds++
		r = &rounds[len(rounds)-1]
	}

	r.Sponsors = append(r.Sponsors, Sponsor{
		Addr:    caller,
		Amount:  sent,
		Message: message,
		At:      now,
	})
	r.Pot += sent

	hallOfFame[caller] += sent
	sortHall()
	return r.ID, nil
}

// applyClaim serves one cup to `caller` from the open round.
func applyClaim(caller address) (int, error) {
	r := currentRound()
	if r == nil {
		return 0, errors.New("the pot is empty — no round is open")
	}
	if r.ClaimedBy[caller] {
		return 0, errors.New("you already had a cup this round")
	}
	if r.CupsClaimed == 0 && isSponsor(r, caller) {
		return 0, errors.New("the sponsor cannot drink the first cup of their own round")
	}

	r.Pot -= CupPrice
	r.CupsClaimed++
	r.ClaimedBy[caller] = true
	totalCupsServed++

	recentClaims = append([]Claim{{
		RoundID: r.ID,
		Claimer: caller,
		At:      time.Now().Unix(),
	}}, recentClaims...)
	if len(recentClaims) > maxRecentClaims {
		recentClaims = recentClaims[:maxRecentClaims]
	}
	return r.ID, nil
}

// sortHall rebuilds hallOrder sorted by lifetime sponsorship (desc).
// Bubble sort: deterministic and dependency-free at this scale.
func sortHall() {
	hallOrder = make([]address, 0, len(hallOfFame))
	for a := range hallOfFame {
		hallOrder = append(hallOrder, a)
	}
	for i := 0; i < len(hallOrder); i++ {
		for j := i + 1; j < len(hallOrder); j++ {
			if hallOfFame[hallOrder[i]] < hallOfFame[hallOrder[j]] {
				hallOrder[i], hallOrder[j] = hallOrder[j], hallOrder[i]
			}
		}
	}
}

// --- exported crossing functions (thin wrappers over the state machine) ---

// BuyRound buys a round for the tavern. Attach the GNOT with the call:
//
//	gnokey maketx call -pkgpath <this realm> -func BuyRound \
//	  -args "Cheers everyone!" -send 5000000ugnot ...
func BuyRound(cur realm, message string) (string, error) {
	if !cur.Previous().IsUserCall() {
		return "", errors.New("only user-call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	sent := unsafe.OriginSend().AmountOf(Denom)

	id, err := applyBuyRound(caller, sent, message)
	if err != nil {
		return "", err
	}
	r := &rounds[len(rounds)-1]
	return "Round #" + strconv.Itoa(id) + " — pot now " +
		fmtGNOT(r.Pot) + " (" + strconv.Itoa(cupsLeft(r)) + " cups left). Cheers!", nil
}

// ClaimCup claims one cup (1 GNOT) from the open round's pot.
func ClaimCup(cur realm) (string, error) {
	if !cur.Previous().IsUserCall() {
		return "", errors.New("only user-call (maketx call) accepted")
	}
	caller := cur.Previous().Address()

	id, err := applyClaim(caller)
	if err != nil {
		return "", err
	}

	// Pay the cup out of the realm's own balance. State was updated
	// first; if this send fails the whole transaction reverts.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if b.GetCoin(realmAddr, Denom) < CupPrice {
		panic("realm balance cannot cover a cup")
	}
	b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin(Denom, CupPrice)))

	return "Cup served from round #" + strconv.Itoa(id) + ". Enjoy!", nil
}

// --- getters ---

// GetPot returns the ugnot currently in the open round's pot (0 if none).
func GetPot() int64 {
	if r := currentRound(); r != nil {
		return r.Pot
	}
	return 0
}

// GetRoundID returns the current/last round number (0 before round #1).
func GetRoundID() int {
	return len(rounds)
}

// GetTotalCupsServed returns the lifetime number of cups served.
func GetTotalCupsServed() int {
	return totalCupsServed
}

// GetSponsored returns the lifetime ugnot sponsored by an address.
func GetSponsored(who address) int64 {
	return hallOfFame[who]
}

// --- rendering ---

func cupsLeft(r *Round) int {
	return int(r.Pot / CupPrice)
}

// fmtGNOT renders ugnot as a GNOT amount, e.g. 1500000 -> "1.5 GNOT".
func fmtGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac+1000000, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// escapeMD escapes markdown metacharacters so user content cannot
// break the page layout or inject links/images.
func escapeMD(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '#', '>', '|':
			b.WriteString("\\")
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// Render is the gnoweb entry point: "" = tavern front page,
// "history" = past rounds.
func Render(path string) string {
	switch path {
	case "":
		return renderFront()
	case "history":
		return renderHistory()
	default:
		return "# Buy a Round — Tavern Pot\n\nPage not found.\n\n[← Back to the tavern](" + gRealmPath + ")\n"
	}
}

func renderFront() string {
	var b strings.Builder
	b.WriteString("# 🍺 Buy a Round — The Tavern Pot\n\n")
	b.WriteString("One pot for the whole tavern. **Anyone can buy a round** — " +
		"drop GNOT in the pot and strangers drink on you. **Anyone can claim one cup** " +
		"(1 GNOT) per round while the pot lasts. When it runs dry, the next hero opens a new round.\n\n")
	b.WriteString("---\n\n")

	r := currentRound()
	if r == nil {
		b.WriteString("## The pot is empty 🪣\n\n")
		b.WriteString("No round is open. Be the one who starts round #" +
			strconv.Itoa(len(rounds)+1) + " — buy a round below!\n\n")
	} else {
		b.WriteString("## Round #" + strconv.Itoa(r.ID) + " is pouring 🍻\n\n")
		b.WriteString("- **In the pot:** " + fmtGNOT(r.Pot) + " — **" +
			strconv.Itoa(cupsLeft(r)) + " cups left**\n")
		b.WriteString("- **Cups served this round:** " + strconv.Itoa(r.CupsClaimed) + "\n\n")
		b.WriteString("### This round's sponsors\n\n")
		for _, s := range r.Sponsors {
			b.WriteString("- " + s.Addr.String() + " — " + fmtGNOT(s.Amount))
			if s.Message != "" {
				b.WriteString(" — *\"" + escapeMD(s.Message) + "\"*")
			}
			b.WriteString("\n")
		}
		b.WriteString("\n")
	}

	if len(recentClaims) > 0 {
		b.WriteString("### Recently served\n\n")
		for _, c := range recentClaims {
			b.WriteString("- 🍺 " + c.Claimer.String() + " (round #" + strconv.Itoa(c.RoundID) + ")\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("## 🏆 Hall of Fame — lifetime sponsors\n\n")
	if len(hallOrder) == 0 {
		b.WriteString("Nobody has bought a round yet. Immortality is cheap: 1 GNOT.\n\n")
	} else {
		for i, a := range hallOrder {
			b.WriteString(strconv.Itoa(i+1) + ". " + a.String() + " — " + fmtGNOT(hallOfFame[a]) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("**Tavern totals:** " + strconv.Itoa(totalRounds) + " rounds · " +
		strconv.Itoa(totalCupsServed) + " cups served\n\n")

	b.WriteString("---\n\n")
	b.WriteString("## How to play\n\n")
	b.WriteString("From the **Actions tab** above (or `gnokey maketx call`):\n\n")
	b.WriteString("- **BuyRound** — attach at least 1 GNOT with the call (`-send 5000000ugnot` buys 5 cups) and leave a shout as the argument.\n")
	b.WriteString("- **ClaimCup** — take your 1 GNOT cup. One per address per round; the round's sponsor can't drink its first cup.\n\n")
	b.WriteString("[Past rounds & full history](" + gRealmPath + ":history)\n")
	return b.String()
}

func renderHistory() string {
	var b strings.Builder
	b.WriteString("[← Back to the tavern](" + gRealmPath + ")\n\n")
	b.WriteString("# Past Rounds\n\n")
	if len(rounds) == 0 {
		b.WriteString("No rounds yet.\n")
		return b.String()
	}
	start := 0
	if len(rounds) > 10 {
		start = len(rounds) - 10 // show the latest 10
	}
	for i := len(rounds) - 1; i >= start; i-- {
		r := rounds[i]
		var sponsored int64
		for _, s := range r.Sponsors {
			sponsored += s.Amount
		}
		b.WriteString("## Round #" + strconv.Itoa(r.ID) + "\n\n")
		b.WriteString("- Sponsored: " + fmtGNOT(sponsored) + " · Cups served: " +
			strconv.Itoa(r.CupsClaimed) + " · Left in pot: " + fmtGNOT(r.Pot) + "\n")
		for _, s := range r.Sponsors {
			b.WriteString("- " + s.Addr.String() + " — " + fmtGNOT(s.Amount))
			if s.Message != "" {
				b.WriteString(" — *\"" + escapeMD(s.Message) + "\"*")
			}
			b.WriteString("\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}
