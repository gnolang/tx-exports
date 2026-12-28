package blackjack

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

// Fee returns what an answer of the house costs the player.
func Fee() int64 { return fee }

// Bond returns what is attached to an ask besides the fee.
func Bond() int64 {
	if 3*fee > LeastBond {
		return 3 * fee
	}
	return LeastBond
}

// InPlay returns how many seats are taken.
func InPlay() int64 { return int64(strings.Count(index, "+")) }

// JSON returns the table's state as a JSON object, for clients. closed says why asking for a
// seat is of no use now; room is about the limit it would get. house is who opened the table, "" if it is closed or
// they do not run it any more, and closedBy who closed it last, "" if nobody has since it was opened. owner is who owns the deed. forSale does not close the table. maxBet is the highest bet that fits into room.
func JSON() string {
	why, room := noSeat()
	by := house
	if !isOpen() {
		by = ""
	}
	return `{"path":` + strconv.Quote(path) + `,"address":"` + self.String() +
		`","held":` + itoa(Held()) + `,"reserved":` + itoa(reserved) +
		`,"staked":` + itoa(staked) + `,"paid":` + itoa(paid) +
		`,"closed":` + strconv.Quote(why) + `,"house":"` + by.String() + `","closedBy":"` + closer.String() + `","shift":` + itoa(shift) +
		`,"floor":` + itoa(floor) + `,"forSale":` + strconv.FormatBool(consigned()) +
		`,"fee":` + itoa(fee) + `,"bond":` + itoa(Bond()) +
		`,"decks":` + strconv.Itoa(decks) + `,"hitSoft17":` + strconv.FormatBool(hitSoft17) +
		`,"minBet":` + itoa(minBet) + `,"room":` + itoa(room) + `,"maxBet":` + itoa(room/maxRisk/2*2) +
		`,"asked":` + itoa(nextSeat) + `,"finished":` + itoa(results) + `,"inPlay":` + itoa(InPlay()) +
		`,"owner":"` + deeds.Owner(path).String() + `","epoch":` + itoa(deeds.Epoch(path)) +
		`,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// SeatJSON returns a player's seat, taken or their last one, as a JSON object; null if they
// have none, or somebody else has sat in its place since.
func SeatJSON(player address) string {
	i := find(player)
	if i < 0 || slots[i].v == "" { // an empty slot has a name in the index too: zeros
		return "null"
	}
	return load(i).json()
}

// SeatsJSON returns the seats in one state as a JSON list: "asked", "ready", "waits", "turn" or "over"; and
// with "" all that are taken, which are those in the first four.
func SeatsJSON(state string) string {
	if state != "" && state != Asked && state != Ready && state != Waits && state != Turn && state != Over {
		panic("no such state")
	}
	var out []string
	for i := range slots {
		if state != "" && slots[i].is(state) || state == "" && index[i*entryLen] == '+' {
			out = append(out, load(i).json())
		}
	}
	return "[" + strings.Join(out, ",") + "]"
}

// json shows a seat. log, game, paid, how and payout are those of the hand in play or the last one, whose
// number in [Domain] is hands-1. game is in the form of the rules package's String, "" before the first.
func (s *seat) json() string {
	game, paid := "", int64(0)
	if s.game != nil {
		game, paid = s.game.String(), s.game.Paid()
	}
	return `{"id":` + itoa(s.id) + `,"player":"` + s.player.String() + `","state":"` + s.state +
		`","step":` + itoa(s.step) + `,"hands":` + itoa(s.hands) + `,"at":` + itoa(s.at) + `,"due":` + itoa(s.due) + `,"house":"` + s.house.String() + `","number":"` + s.number +
		`","limit":` + itoa(s.limit) + `,"maxBet":` + itoa(s.limit/maxRisk/2*2) + `,"least":` + itoa(s.least) + `,"fee":` + itoa(s.fee) + `,"bond":` + itoa(s.bond) +
		`,"decks":` + strconv.Itoa(s.decks) + `,"hitSoft17":` + strconv.FormatBool(s.soft17) +
		`,"log":"` + s.log + `","game":"` + game + `","paid":` + itoa(paid) + `,"how":"` + s.how + `","payout":` + itoa(s.payout) + `}`
}

// Render shows the table's state. It takes no input from the path.
func Render(_ string) string {
	s17 := "stands on"
	if hitSoft17 {
		s17 = "takes a card on a soft"
	}
	out := "# blackjack\n\n**Test tokens only.** The house and the player make every card together. Neither can choose it or know it beforehand.\n\n"
	out += "- owner: " + deeds.Owner(path).String() + "\n"
	why, room := noSeat()
	if why != "" {
		out += "- **nobody can sit down: " + why + "**\n"
	}
	if consigned() {
		out += "- **for sale**: the game goes on, and nothing can be withdrawn or changed. The seller knows the house's numbers: when you buy, name the least free treasury you accept\n"
	}
	return out + "- rules: " + strconv.Itoa(decks) + " decks, the dealer " + s17 + " 17, a natural pays 3 to 2\n" +
		"- smallest bet: " + itoa(minBet) + Denom + ", highest in a new seat: " + itoa(room/maxRisk/2*2) + Denom + "\n- fee for each answer of the house: " + itoa(fee) + Denom +
		"\n- bankroll held: " + itoa(Held()) + Denom + "\n- set aside for " + itoa(InPlay()) + " of " + strconv.Itoa(Seats) + " seats: " + itoa(reserved) + Denom +
		"\n- net treasury: " + itoa(NetTreasury()) + Denom +
		"\n- finished: " + itoa(results) + " hands, " + itoa(staked) + Denom + " paid in, " + itoa(paid) + Denom + " paid out\n"
}
