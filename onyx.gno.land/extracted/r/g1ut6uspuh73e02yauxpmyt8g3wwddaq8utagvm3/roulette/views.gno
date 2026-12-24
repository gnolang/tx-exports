package roulette

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

func Path() string       { return path }
func Address() address   { return self }
func Held() int64        { return coinio.HeldAt(self, Denom) }
func Reserved() int64    { return reserved }
func Liabilities() int64 { return reserved }
func NetTreasury() int64 { return Held() - reserved }
func Staked() int64      { return staked }
func Paid() int64        { return paid }
func Floor() int64       { return floor }

// InPlay returns how many seats are taken.
func InPlay() int64 { return int64(strings.Count(index, "+")) }

// Room returns the limit a new seat would get now, 0 if nobody can sit down.
func Room() int64 {
	most := room(Held())
	if most < minSpin || noSeat() != "" {
		return 0
	}
	return most
}

// Tickets returns the numbers of the unused tickets, oldest first, separated by commas.
// Choose one at random: two players who choose the same one get in each other's way.
func Tickets() string {
	var out []string
	for i := 0; i < len(tickets) && sealed(); i += ticketLen {
		out = append(out, itoa(num(tickets[i:i+19])))
	}
	return strings.Join(out, ",")
}

// Ticket returns the end of the chain behind an unused ticket.
func Ticket(n int64) string {
	i := findTicket(n)
	if i < 0 {
		panic("no such ticket")
	}
	return tickets[i+19 : i+ticketLen]
}

// FirstOurs returns the first seat number sealed since the sealer last changed, or the next one
// if nobody has sealed since then. The seats before it were usually sealed by an earlier house.
// During a sale it says nothing.
func FirstOurs() int64 {
	if sealed() {
		return firstOurs
	}
	return nextTicket
}

// JSON returns the table's state as a JSON object, for clients. hands is the number of seats
// ever taken, inPlay of those taken now, and finished of the results: the house's program
// reads every table of Casino Roll in these words.
func JSON() string {
	return `{"path":` + strconv.Quote(path) + `,"address":"` + self.String() +
		`","held":` + itoa(Held()) + `,"reserved":` + itoa(reserved) +
		`,"staked":` + itoa(staked) + `,"paid":` + itoa(paid) +
		`,"closed":` + strconv.Quote(noSeat()) + `,"openUntil":` + itoa(openUntil) + `,"floor":` + itoa(floor) +
		`,"tickets":` + strconv.Itoa(numTickets()) + `,"nextTicket":` + itoa(nextTicket) + `,"firstOurs":` + itoa(FirstOurs()) +
		`,"consigned":` + strconv.FormatBool(consigned()) +
		`,"minSpin":` + itoa(minSpin) + `,"room":` + itoa(Room()) + `,"chip":` + itoa(Chip) + `,"bond":` + itoa(Bond) +
		`,"hands":` + itoa(numSeats) + `,"finished":` + itoa(results) + `,"inPlay":` + itoa(InPlay()) +
		`,"epoch":` + itoa(deeds.Epoch(path)) +
		`,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// SeatJSON returns a player's seat, taken or their last one, as a JSON object; null if they
// have none.
func SeatJSON(player address) string {
	i := find(player)
	if i < 0 || slots[i].v == "" { // an empty slot has a name in the index too: zeros
		return "null"
	}
	return load(i).json()
}

// Waiting returns the seats whose spin waits for the house as a JSON list, longest first, at
// most limit of them, up to 100, after skipping offset. Turns does so for the seats whose
// player may spin. Cuts is always empty: other tables have a third kind.
func Waiting(offset, limit int) string { return list(Spinning, offset, limit) }

func Turns(offset, limit int) string { return list(Ready, offset, limit) }

func Cuts(offset, limit int) string { return "[]" }

func list(state string, offset, limit int) string {
	if offset < 0 || limit < 1 || limit > 100 {
		panic("offset must not be negative and limit must be 1..100")
	}
	var out []string
	for i, s := range alive(state) {
		if i >= offset && len(out) < limit {
			out = append(out, s.json())
		}
	}
	return "[" + strings.Join(out, ",") + "]"
}

// Results returns the last [KeepResults] results as a JSON list, newest first. Older ones are
// in the chain's Spun and Landed events, with all that is needed to check them.
func Results() string {
	var out []string
	for i := results - 1; i >= 0 && i >= results-KeepResults; i-- {
		out = append(out, recent.Get(pad(i%KeepResults)).(string))
	}
	return "[" + strings.Join(out, ",") + "]"
}

// json shows a seat. stake, bets, text, pocket and payout are those of its last spin; pocket
// is -1 if there is none yet.
func (s *seat) json() string {
	return `{"id":` + itoa(s.id) + `,"player":"` + s.player.String() + `","state":"` + s.state +
		`","step":` + itoa(s.step) + `,"at":` + itoa(s.at) + `,"due":` + itoa(s.due) + `,"number":"` + s.number +
		`","limit":` + itoa(s.limit) + `,"least":` + itoa(s.least) + `,"bond":` + itoa(s.bond) + `,"aside":` + itoa(s.aside) + `,` + s.spin() + `}`
}

// result shows a finished spin. step counts from 0, as in [Domain]. how is "conceded" if the
// house did not answer; number is then the last one it did show.
func (s *seat) result(how string) string {
	return `{"id":` + itoa(s.id) + `,"player":"` + s.player.String() + `","step":` + itoa(s.step-1) +
		`,"number":"` + s.number + `","how":"` + how + `",` + s.spin() + `}`
}

func (s *seat) spin() string {
	return `"stake":` + itoa(s.stake) + `,"bets":"` + s.bets + `","text":"` + s.text + `","pocket":` + itoa(s.pocket) + `,"payout":` + itoa(s.payout)
}

// Render shows the table's state. It takes no input from the path.
func Render(_ string) string {
	out := "# roulette\n\n**Test tokens only.** European, with a single zero. The house and the player make every number together. Neither can choose it or know it beforehand.\n\n"
	out += "- owner: " + deeds.Owner(path).String() + "\n"
	if why := noSeat(); why != "" {
		out += "- **nobody can sit down: " + why + "**\n"
	}
	out += "- smallest spin: " + itoa(minSpin) + Denom + "\n- a new seat may cost the house, per spin: " + itoa(Room()) + Denom +
		"\n- bankroll held: " + itoa(Held()) + Denom + "\n- set aside for " + itoa(InPlay()) + " of " + strconv.Itoa(Seats) + " seats: " + itoa(reserved) + Denom +
		"\n- net treasury: " + itoa(NetTreasury()) + Denom +
		"\n- finished: " + itoa(staked) + Denom + " played, " + itoa(paid) + Denom + " paid out\n\n"
	if results == 0 {
		return out + "No ball has landed yet.\n"
	}
	return out + "Results so far: " + itoa(results) + "\n"
}
