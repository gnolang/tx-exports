package raffle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Lucky Gnome Raffle — a tavern raffle on Gno.land (Onyx testnet).
//
// How it works:
//   - One ticket costs exactly 1 GNOT (1_000_000 ugnot).
//   - A round holds 10 tickets, at most one per address.
//   - When the 10th ticket lands, the block height of that moment is
//     locked in as the draw seed. Anyone can then call Draw: the winner
//     is tickets[seed % 10] and the whole 10 GNOT pot goes to the winner.
//   - Before a round fills, a ticket holder can Refund to get their
//     1 GNOT back, so funds are never stuck in an unfilled round.
//
// Randomness note (honest): the draw seed is the block height when the
// round filled. That is deterministic and fixed before anyone calls
// Draw, so the drawer cannot pick a favourable moment — but a block
// producer could in principle influence the height. Good enough for a
// testnet tavern game; a mainnet version would use a VRF or
// commit-reveal scheme instead.

// TicketPrice is the cost of one ticket, in ugnot (1 GNOT).
const TicketPrice = 1000000

// TicketsPerRound is how many tickets fill one round.
const TicketsPerRound = 10

// MaxWinnersKept is how many past winners Render shows.
const MaxWinnersKept = 10

// Winner records one finished round.
type Winner struct {
	Round  int
	Winner address
	Pot    int64 // ugnot
}

var (
	round     int
	tickets   []address
	drawSeed  int64 // block height when the round filled
	seedSet   bool  // true once the round filled (seed 0 is a valid height)
	winners   []Winner
	totalSold int
)

// winnerIndex picks the winning ticket from a locked-in seed.
// Pure function, unit-tested.
func winnerIndex(seed int64, n int) int {
	if n <= 0 {
		panic("no tickets")
	}
	if seed < 0 {
		seed = -seed
	}
	return int(seed % int64(n))
}

// findTicket returns the position of a in tickets, or -1.
func findTicket(a address) int {
	for i, t := range tickets {
		if t == a {
			return i
		}
	}
	return -1
}

// BuyTicket buys one ticket for exactly 1 GNOT.
// The two checks below are a pair (see effective-gno.md, "Verifying
// inbound Coin payments"): IsUserCall guarantees the -send coins really
// landed at this realm, and the OriginSend check guarantees the amount.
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
	if findTicket(caller) >= 0 {
		panic("one ticket per address per round")
	}
	tickets = append(tickets, caller)
	totalSold++
	if len(tickets) == TicketsPerRound {
		drawSeed = runtime.ChainHeight()
		seedSet = true
	}
}

// Draw finishes a full round: picks the winner from the locked-in seed
// and pays the whole pot. Callable by anyone, once the round is full.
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
	// One balance read, by denom (see AGENTS.md: never GetCoins here).
	if banker_.GetCoin(realmAddr, "ugnot") < pot {
		panic("realm balance below pot")
	}
	banker_.SendCoins(realmAddr, winner, chain.NewCoins(chain.NewCoin("ugnot", pot)))
	winners = append(winners, Winner{Round: round, Winner: winner, Pot: pot})
	if len(winners) > MaxWinnersKept {
		winners = winners[1:]
	}
	round++
	tickets = nil
	drawSeed = 0
	seedSet = false
}

// Refund returns one ticket's 1 GNOT to its holder, before the round
// fills. The ticket is removed, so the holder can buy again later.
func Refund(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	if len(tickets) >= TicketsPerRound {
		panic("round is full, call Draw first")
	}
	caller := cur.Previous().Address()
	pos := findTicket(caller)
	if pos < 0 {
		panic("no ticket to refund")
	}
	tickets = append(tickets[:pos], tickets[pos+1:]...)
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", TicketPrice)))
}

// --- read-only getters (used by the web UI via qeval) ---

func GetRound() int {
	return round
}

func TicketsSold() int {
	return len(tickets)
}

func PotSize() int64 {
	return int64(len(tickets)) * TicketPrice
}

func IsFull() bool {
	return len(tickets) == TicketsPerRound
}

func GetDrawSeed() int64 {
	return drawSeed
}

func TicketHolder(i int) address {
	return tickets[i]
}

func TotalSold() int {
	return totalSold
}

func WinnersCount() int {
	return len(winners)
}

func WinnerAt(i int) Winner {
	return winners[i]
}

// Render shows the raffle status as markdown (gnoweb page).
func Render(_ string) string {
	out := "# Lucky Gnome Raffle\n\n"
	out += "One ticket = 1 GNOT. 10 tickets fill a round, then anyone calls Draw and the winner takes the whole 10 GNOT pot.\n\n"
	out += "## Round " + strconv.Itoa(round) + "\n\n"
	out += "- Tickets sold: " + strconv.Itoa(len(tickets)) + " / " + strconv.Itoa(TicketsPerRound) + "\n"
	out += "- Pot: " + strconv.FormatInt(PotSize(), 10) + " ugnot (" + strconv.FormatInt(PotSize()/1000000, 10) + " GNOT)\n"
	if IsFull() {
		out += "- Status: FULL — call Draw!\n"
	} else {
		out += "- Status: open — call BuyTicket with `-send 1000000ugnot`\n"
	}
	out += "\n## Tickets this round\n\n"
	if len(tickets) == 0 {
		out += "No tickets yet. Be the first gnome at the table.\n"
	} else {
		for i, t := range tickets {
			out += strconv.Itoa(i+1) + ". " + t.String() + "\n"
		}
	}
	out += "\n## Past winners\n\n"
	if len(winners) == 0 {
		out += "No rounds finished yet.\n"
	} else {
		for _, w := range winners {
			out += "Round " + strconv.Itoa(w.Round) + ": " + w.Winner.String() + " won " + strconv.FormatInt(w.Pot/1000000, 10) + " GNOT\n"
		}
	}
	return out
}
