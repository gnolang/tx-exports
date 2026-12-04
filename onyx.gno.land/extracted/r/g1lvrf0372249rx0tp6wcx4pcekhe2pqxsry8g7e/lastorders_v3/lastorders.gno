package lastorders_v3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	bellringer "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2"
	"strconv"
	"time"
)

const (
	RAFFLE_TIP int64 = 5000
	TICKET_PRICE int64 = 10000
)

type Raffle struct {
	BellID   string
	Label    string
	Creator  address
	ClosesAt time.Time
	Tickets  []address
	Pot      int64
	Status   string
	Winner   string
}

var raffle Raffle

// CreateRaffle schedules Close and escrows its GNOT keeper tip.
func CreateRaffle(cur realm, label string, closesAt time.Time) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("raffle creation must be a direct user call")
	}
	return createRaffle(cur, label, closesAt)
}

func createRaffle(cur realm, label string, closesAt time.Time) string {
	if raffle.Status == "Open" {
		panic("close the active raffle before creating another")
	}
	if !closesAt.After(time.Now()) {
		panic("closing time must be in the future")
	}
	if unsafe.OriginSend().AmountOf("ugnot") != RAFFLE_TIP ||
		unsafe.OriginSend().String() != chain.NewCoins(chain.NewCoin("ugnot", RAFFLE_TIP)).String() {
		panic("attach exactly 5000ugnot as the keeper tip")
	}

	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2"), chain.NewCoins(chain.NewCoin("ugnot", RAFFLE_TIP)))
	bellID := bellringer.ScheduleFromRealm(cross(cur), label, closesAt, cur.PkgPath(), "Close", RAFFLE_TIP)

	raffle = Raffle{
		BellID: bellID, Label: label, Creator: unsafe.OriginCaller(),
		ClosesAt: closesAt, Tickets: []address{}, Pot: 0,
		Status: "Open", Winner: "",
	}
	chain.Emit("RaffleCreated", "bellID", bellID, "label", label)
	return bellID
}

// CreateRaffleIn accepts a relative delay, which is easier to use in gnoweb forms.
func CreateRaffleIn(cur realm, label string, closesInSeconds int64) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("raffle creation must be a direct user call")
	}
	if closesInSeconds < 30 || closesInSeconds > 604800 {
		panic("close delay must be between 30 seconds and 7 days")
	}
	return createRaffle(cur, label, time.Now().Add(time.Duration(closesInSeconds)*time.Second))
}

// BuyTicket requires exactly 10000ugnot (0.01 GNOT) and records the original signer.
func BuyTicket(cur realm, bellID string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("BuyTicket must be called directly by a user")
	}
	buyTicket(cur, bellID)
}

func buyTicket(cur realm, bellID string) {
	if raffle.Status != "Open" || raffle.BellID != bellID {
		panic("raffle is not open")
	}
	if !time.Now().Before(raffle.ClosesAt) {
		panic("ticket sales have closed")
	}
	if unsafe.OriginSend().AmountOf("ugnot") != TICKET_PRICE ||
		unsafe.OriginSend().String() != chain.NewCoins(chain.NewCoin("ugnot", TICKET_PRICE)).String() {
		panic("attach exactly 10000ugnot for one ticket")
	}
	raffle.Tickets = append(raffle.Tickets, unsafe.OriginCaller())
	raffle.Pot += TICKET_PRICE
	chain.Emit("RaffleTicket", "bellID", bellID, "buyer", unsafe.OriginCaller().String())
}

// Close is the public no-argument action called by the keeper after the deadline.
func Close(cur realm) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Close must be triggered by a user/keeper transaction")
	}
	closeRaffle(cur)
}

func closeRaffle(cur realm) {
	if raffle.Status != "Open" {
		panic("no open raffle")
	}
	if time.Now().Before(raffle.ClosesAt) {
		panic("raffle is not due")
	}
	bellringer.Ring(cross(cur), raffle.BellID)

	if len(raffle.Tickets) == 0 {
		raffle.Winner = "No tickets; no pot was collected"
	} else {
		index := pickWinnerIndex(len(raffle.Tickets), runtime.ChainHeight())
		winner := raffle.Tickets[index]
		bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bank.SendCoins(cur.Address(), winner, chain.NewCoins(chain.NewCoin("ugnot", raffle.Pot)))
		raffle.Winner = winner.String()
	}
	raffle.Status = "Closed"
	chain.Emit("RaffleClosed", "bellID", raffle.BellID, "winner", raffle.Winner, "pot", strconv.FormatInt(raffle.Pot, 10))
}

// pickWinnerIndex is explicitly demo-only: public block height is predictable and
// must never be used as randomness for valuable or adversarial prizes.
func pickWinnerIndex(ticketCount int, entropy int64) int {
	if ticketCount <= 0 {
		return -1
	}
	if entropy < 0 {
		entropy = -entropy
	}
	return int(entropy % int64(ticketCount))
}

func GetRaffle() Raffle {
	return raffle
}

func Render(path string) string {
	out := "# Last Orders Raffle\n\nA small, deliberately demo-only GNOT raffle. Winner selection is predictable pseudo-randomness based on public block height; do not use it for real prizes.\n\n"
	out += "- Status: **" + raffle.Status + "**\n"
	out += "- Bell ID: " + raffle.BellID + "\n"
	out += "- Label: " + raffle.Label + "\n"
	out += "- Closes: " + raffle.ClosesAt.String() + "\n"
	out += "- Tickets: " + strconv.Itoa(len(raffle.Tickets)) + "\n"
	out += "- Pot: " + strconv.FormatInt(raffle.Pot, 10) + " ugnot\n"
	out += "- Winner: " + raffle.Winner + "\n\n"
	out += "Ticket price: 10000 ugnot (0.01 GNOT). Creator attaches 5000 ugnot for the keeper tip when calling CreateRaffleIn.\n"
	out += "The keeper calls Close after the deadline; Close rings Bellringer before distributing the pot."
	return out
}
