package dice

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

// InPlay returns how many seats are taken.
func InPlay() int64 { return int64(strings.Count(index, "+")) }

// JSON returns the table's state as a JSON object, for clients. closed says why asking for a
// seat is of no use now; room is the limit it would get. house is who opened the table, "" if it is closed or
// they do not run it any more, and closedBy who closed it last, "" if nobody has since it was opened. owner is who owns the deed. forSale does not close the table. back is what
// the odds give back, in basis points. last has the last rolls, two digits each, newest first.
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
		`,"fee":` + itoa(fee) + `,"bond":` + itoa(Bond) +
		`,"minBet":` + itoa(minBet) + `,"back":` + itoa(back) + `,"room":` + itoa(room) +
		`,"asked":` + itoa(nextSeat) + `,"finished":` + itoa(results) + `,"inPlay":` + itoa(InPlay()) +
		`,"last":"` + last + `","owner":"` + deeds.Owner(path).String() + `","epoch":` + itoa(deeds.Epoch(path)) +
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

// SeatsJSON returns the seats in one state as a JSON list: "asked", "ready", "waits" or "over"; and with ""
// all that are taken, which are those in the first three.
func SeatsJSON(state string) string {
	if state != "" && state != Asked && state != Ready && state != Waits && state != Over {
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

// json shows a seat. stake, target, text, roll and payout are those of its last bet, whose number in
// [Domain] is step-1; roll is -1 if there is none yet, or if the house never showed it. aside is what the bet brings if it wins.
func (s *seat) json() string {
	return `{"id":` + itoa(s.id) + `,"player":"` + s.player.String() + `","state":"` + s.state +
		`","step":` + itoa(s.step) + `,"at":` + itoa(s.at) + `,"due":` + itoa(s.due) + `,"house":"` + s.house.String() + `","number":"` + s.number +
		`","limit":` + itoa(s.limit) + `,"least":` + itoa(s.least) + `,"back":` + itoa(s.back) + `,"fee":` + itoa(s.fee) + `,"bond":` + itoa(s.bond) + `,"aside":` + itoa(s.aside) +
		`,"stake":` + itoa(s.stake) + `,"target":` + itoa(s.target) + `,"text":"` + s.text + `","roll":` + itoa(s.roll) + `,"payout":` + itoa(s.payout) + `}`
}

// Render shows the table's state. It takes no input from the path.
func Render(_ string) string {
	out := "# dice\n\n**Test tokens only.** Bet that a roll from 0 to 99 is below your target. The house and the player make every roll together. Neither can choose it or know it beforehand.\n\n"
	out += "- owner: " + deeds.Owner(path).String() + "\n"
	why, room := noSeat()
	if why != "" {
		out += "- **nobody can sit down: " + why + "**\n"
	}
	if consigned() {
		out += "- **for sale**: the game goes on, and nothing can be withdrawn or changed. The seller knows the house's numbers: when you buy, name the least free treasury you accept\n"
	}
	out += "- smallest bet: " + itoa(minBet) + Denom + "\n- the odds give back " + itoa(back) + " of 10000" + "\n- fee for each answer of the house: " + itoa(fee) + Denom +
		"\n- a new seat may cost the house, per bet: " + itoa(room) + Denom +
		"\n- bankroll held: " + itoa(Held()) + Denom + "\n- set aside for " + itoa(InPlay()) + " of " + strconv.Itoa(Seats) + " seats: " + itoa(reserved) + Denom +
		"\n- net treasury: " + itoa(NetTreasury()) + Denom +
		"\n- finished: " + itoa(staked) + Denom + " played, " + itoa(paid) + Denom + " paid out\n\n"
	if results == 0 {
		return out + "Nobody has rolled yet.\n"
	}
	return out + "Results so far: " + itoa(results) + "\n"
}
