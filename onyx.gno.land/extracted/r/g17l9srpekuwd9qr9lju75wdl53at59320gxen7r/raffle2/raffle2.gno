package raffle2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Lucky Gnome Raffle v2 — a tavern raffle realm for Gno.land.
//
// Improvements over v1 (submitted for Gnome Tavern, Dec 2026):
//   - Up to 3 tickets per address per round, so regulars can raise
//     their odds without one whale buying the whole round.
//   - The draw seed mixes the block height at fill time with an
//     FNV-1a hash of the full ticket list, so the result depends on
//     who entered and in what order, not on height alone. The seed
//     is locked the moment the round fills, before Draw can be
//     called, so the drawer cannot pick a favourable moment.
//   - A persistent leaderboard: wins and total pot won per address,
//     plus lifetime stats (rounds played, tickets sold, pot paid).
//   - Refund of one ticket at a time before the round fills, so
//     funds are never stuck in an unfilled round.
//
// Randomness note (honest): height + ticket-list hash is still
// deterministic and a block producer could in principle influence
// height. It is a fair tavern game, not a casino-grade VRF.

const TicketPrice = 1000000 // 1 GNOT in ugnot
const TicketsPerRound = 10
const MaxPerAddress = 3
const MaxWinnersKept = 20

type Winner struct {
	Round  int
	Winner address
	Pot    int64
	Seed   int64
}

var (
	round      int
	tickets    []address
	drawSeed   int64
	seedSet    bool
	winners    []Winner
	totalSold  int
	totalPaid  int64
	winsByAddr = map[address]int{}
	paidByAddr = map[address]int64{}
)

// fnvHash is FNV-1a 64-bit over the ticket list, folded to int64.
func fnvHash(list []address) int64 {
	var h uint64 = 1469598103934665603
	for _, a := range list {
		s := a.String()
		for i := 0; i < len(s); i++ {
			h ^= uint64(s[i])
			h *= 1099511628211
		}
		h ^= 0xff
		h *= 1099511628211
	}
	return int64(h >> 1)
}

func computeSeed(height int64, list []address) int64 {
	seed := height ^ fnvHash(list)
	if seed < 0 {
		seed = -seed
	}
	return seed
}

func winnerIndex(seed int64, n int) int {
	if n <= 0 {
		panic("no tickets")
	}
	if seed < 0 {
		seed = -seed
	}
	return int(seed % int64(n))
}

func countTickets(a address) int {
	n := 0
	for _, t := range tickets {
		if t == a {
			n++
		}
	}
	return n
}

// BuyTicket buys one ticket for exactly 1 GNOT, max 3 per address.
func BuyTicket(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	if unsafe.OriginSend().AmountOf("ugnot") != TicketPrice {
		panic("ticket costs exactly 1 GNOT (1000000 ugnot)")
	}
	if len(tickets) >= TicketsPerRound {
		panic("round is full, call Draw first")
	}
	caller := cur.Previous().Address()
	if countTickets(caller) >= MaxPerAddress {
		panic("max 3 tickets per address per round")
	}
	tickets = append(tickets, caller)
	totalSold++
	if len(tickets) == TicketsPerRound {
		drawSeed = computeSeed(runtime.ChainHeight(), tickets)
		seedSet = true
	}
}

// Draw finishes a full round and pays the whole pot to the winner.
// Callable by anyone once the round is full.
func Draw(cur realm) {
	if len(tickets) != TicketsPerRound {
		panic("round is not full yet")
	}
	if !seedSet {
		panic("draw seed not set")
	}
	winner := tickets[winnerIndex(drawSeed, len(tickets))]
	pot := int64(TicketsPerRound) * TicketPrice
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if banker_.GetCoin(realmAddr, "ugnot") < pot {
		panic("realm balance below pot")
	}
	banker_.SendCoins(realmAddr, winner, chain.NewCoins(chain.NewCoin("ugnot", pot)))
	winners = append(winners, Winner{Round: round, Winner: winner, Pot: pot, Seed: drawSeed})
	if len(winners) > MaxWinnersKept {
		winners = winners[1:]
	}
	winsByAddr[winner]++
	paidByAddr[winner] += pot
	totalPaid += pot
	round++
	tickets = nil
	drawSeed = 0
	seedSet = false
}

// Refund returns one of the caller's tickets before the round fills.
func Refund(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	if len(tickets) >= TicketsPerRound {
		panic("round is full, call Draw first")
	}
	caller := cur.Previous().Address()
	pos := -1
	for i, t := range tickets {
		if t == caller {
			pos = i
		}
	}
	if pos < 0 {
		panic("no ticket to refund")
	}
	tickets = append(tickets[:pos], tickets[pos+1:]...)
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", TicketPrice)))
}

// --- read-only getters ---

func GetRound() int          { return round }
func TicketsSold() int       { return len(tickets) }
func PotSize() int64         { return int64(len(tickets)) * TicketPrice }
func IsFull() bool           { return len(tickets) == TicketsPerRound }
func GetDrawSeed() int64     { return drawSeed }
func TotalSold() int         { return totalSold }
func TotalPaid() int64       { return totalPaid }
func WinnersCount() int      { return len(winners) }
func WinsOf(a address) int   { return winsByAddr[a] }
func PaidTo(a address) int64 { return paidByAddr[a] }
func TicketsOf(a address) int {
	return countTickets(a)
}
func TicketHolder(i int) address { return tickets[i] }
func WinnerAt(i int) Winner      { return winners[i] }

// Render shows the raffle status as markdown on gnoweb.
func Render(_ string) string {
	out := "# Lucky Gnome Raffle v2\n\n"
	out += "One ticket = 1 GNOT, max 3 per address. 10 tickets fill a round, then anyone calls Draw and the winner takes the whole 10 GNOT pot. The draw seed mixes the fill-time block height with a hash of the ticket list and is locked before Draw.\n\n"
	out += "## Round " + strconv.Itoa(round) + "\n\n"
	out += "- Tickets sold: " + strconv.Itoa(len(tickets)) + " / " + strconv.Itoa(TicketsPerRound) + "\n"
	out += "- Pot: " + strconv.FormatInt(PotSize()/1000000, 10) + " GNOT\n"
	if IsFull() {
		out += "- Status: FULL, seed locked at " + strconv.FormatInt(drawSeed, 10) + " — call Draw!\n"
	} else {
		out += "- Status: open — call BuyTicket with `-send 1000000ugnot`\n"
	}
	out += "\n## Tickets this round\n\n"
	if len(tickets) == 0 {
		out += "No tickets yet. Be the first gnome at the table.\n"
	} else {
		for i, t := range tickets {
			out += strconv.Itoa(i+1) + ". " + t.String() + " (odds " + strconv.Itoa(countTickets(t)*10) + "%)\n"
		}
	}
	out += "\n## Past winners\n\n"
	if len(winners) == 0 {
		out += "No rounds finished yet.\n"
	} else {
		for _, w := range winners {
			out += "Round " + strconv.Itoa(w.Round) + ": " + w.Winner.String() + " won " + strconv.FormatInt(w.Pot/1000000, 10) + " GNOT (seed " + strconv.FormatInt(w.Seed, 10) + ")\n"
		}
	}
	out += "\n## Lifetime stats\n\n"
	out += "- Rounds played: " + strconv.Itoa(round) + "\n"
	out += "- Tickets sold: " + strconv.Itoa(totalSold) + "\n"
	out += "- Total pot paid: " + strconv.FormatInt(totalPaid/1000000, 10) + " GNOT\n"
	return out
}
