package blackjack

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

// RenderLimit bounds the rendered list.
const RenderLimit = 20

func Path() string       { return path }
func Address() address   { return self }
func Held() int64        { return coinio.HeldAt(self, Denom) }
func Reserved() int64    { return reserved }
func Liabilities() int64 { return reserved }
func NetTreasury() int64 { return Held() - reserved }
func NumHands() int64    { return numHands }
func InPlay() int64      { return int64((len(cuts) + len(waits) + len(turns)) / entryLen) }
func Staked() int64      { return staked }
func Paid() int64        { return paid }
func Floor() int64       { return floor }

// MaxBet returns the highest bet a new hand may have now, 0 if none can be dealt.
func MaxBet() int64 {
	most := mostFor(Held())
	if most < minBet || closed() != "" {
		return 0
	}
	return most
}

// FirstOurs returns the first hand sealed since the sealer last changed, or the next one if
// nobody has sealed since then. The hands before it were usually sealed by an earlier house.
// During a sale it says nothing.
func FirstOurs() int64 {
	if sealed() {
		return firstOurs
	}
	return nextTicket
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

// JSON returns the table's state as a JSON object, for clients. firstOurs is
// [FirstOurs].
func JSON() string {
	return `{"path":` + strconv.Quote(path) + `,"address":"` + self.String() +
		`","held":` + itoa(Held()) + `,"reserved":` + itoa(reserved) +
		`,"staked":` + itoa(staked) + `,"paid":` + itoa(paid) +
		`,"decks":` + strconv.Itoa(decks) + `,"hitSoft17":` + strconv.FormatBool(hitSoft17) +
		`,"closed":` + strconv.Quote(closed()) + `,"openUntil":` + itoa(openUntil) + `,"floor":` + itoa(floor) +
		`,"tickets":` + strconv.Itoa(numTickets()) + `,"nextTicket":` + itoa(nextTicket) + `,"firstOurs":` + itoa(FirstOurs()) + `,"consigned":` + strconv.FormatBool(consigned()) +
		`,"minBet":` + itoa(minBet) + `,"maxBet":` + itoa(MaxBet()) +
		`,"hands":` + itoa(numHands) + `,"finished":` + itoa(finished) + `,"inPlay":` + itoa(InPlay()) +
		`,"epoch":` + itoa(deeds.Epoch(path)) +
		`,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// HandJSON returns a player's hand in play, or their last one, as a JSON object; null if
// they have no seat.
func HandJSON(player address) string {
	v := seats.Get(player.String())
	if v == nil {
		return "null"
	}
	return load(player.String(), v.(string)).json()
}

// Waiting returns the hands that wait for the house as a JSON list, longest first, at most
// limit of them, up to 100, after skipping offset. Turns does so for the hands that wait for
// a move, and Cuts for those not cut yet.
func Waiting(offset, limit int) string { return list(waits, offset, limit) }

func Turns(offset, limit int) string { return list(turns, offset, limit) }

func Cuts(offset, limit int) string { return list(cuts, offset, limit) }

func list(hands string, offset, limit int) string {
	if offset < 0 || limit < 1 || limit > 100 {
		panic("offset must not be negative and limit must be 1..100")
	}
	var out []string
	for i := offset * entryLen; i < len(hands) && len(out) < limit; i += entryLen {
		out = append(out, HandJSON(address(hands[i+19:i+entryLen])))
	}
	return "[" + strings.Join(out, ",") + "]"
}

// Results returns the last [KeepResults] finished hands as a JSON list, newest first.
// Older ones are in the chain's Cards events, with all that is needed to replay them.
func Results() string {
	var out []string
	for i := finished - 1; i >= 0 && i >= finished-KeepResults; i-- {
		out = append(out, recent.Get(pad(i%KeepResults)).(string))
	}
	return "[" + strings.Join(out, ",") + "]"
}

// json shows a hand. game is in the form of the rules package's String.
func (s *seat) json() string {
	return `{"id":` + itoa(s.id) + `,"player":"` + s.player.String() + `","state":"` + s.state +
		`","step":` + itoa(s.step) + `,"due":` + itoa(s.due) +
		`,"number":"` + s.number + `","log":"` + s.log + `","game":"` + s.game.String() + `","paid":` + itoa(s.game.Paid()) +
		`,"payout":` + itoa(s.payout) + `}`
}

// Render shows the table's state. It takes no input from the path.
func Render(_ string) string {
	s17 := "stands on"
	if hitSoft17 {
		s17 = "takes a card on a soft"
	}
	out := "# blackjack\n\n**Test tokens only.** The house and the player make every card together. Neither can choose it or know it beforehand.\n\n"
	out += "- owner: " + deeds.Owner(path).String() + "\n"
	if why := closed(); why != "" {
		out += "- **no new hands: " + why + "**\n"
	}
	out += "- rules: " + strconv.Itoa(decks) + " decks, the dealer " + s17 + " 17, a natural pays 3 to 2\n" +
		"- bankroll held: " + itoa(Held()) + Denom + "\n- set aside for " + itoa(InPlay()) + " hands in play: " + itoa(reserved) + Denom +
		"\n- net treasury: " + itoa(NetTreasury()) + Denom + "\n- highest bet now: " + itoa(MaxBet()) + Denom +
		"\n- finished: " + itoa(staked) + Denom + " paid in, " + itoa(paid) + Denom + " paid out\n\n"
	if InPlay() == 0 {
		return out + "No hand is on the table.\n"
	}
	out += "| hand | player | waits for | game |\n|---|---|---|---|\n"
	all := waits + turns + cuts
	for i := 0; i < len(all) && i < RenderLimit*entryLen; i += entryLen {
		player, waits := all[i+19:i+entryLen], "its player"
		s := load(player, seats.Get(player).(string))
		if s.waitsForHouse() {
			waits = "the house"
		}
		out += "| " + itoa(s.id) + " | " + player + " | " + waits + " | " + s.game.String() + " |\n"
	}
	return out
}
