package hearthstead

import (
	"chain"
	"crypto/sha256"
	"strconv"
	"time"
)

// Once the Tavern stands, the innkeeper posts one order a day for two
// materials. The first OrderWinners villagers to deliver it are paid in gold.
const (
	OrderWinners       = 3
	OrderRep     int64 = 20
)

type Order struct {
	Day    int64
	ResA   int
	QtyA   int64
	ResB   int
	QtyB   int64
	Reward int64 // gold
}

var (
	orderDay     int64 = -1
	orderFillers []address
)

// orderFor derives a day's order from a hash of the day number.
func orderFor(day int64) Order {
	h := sha256.Sum256([]byte("hearthstead/tavern/" + strconv.FormatInt(day, 10)))
	a := int(h[0]) % 3 // wood, stone or food
	b := (a + 1 + int(h[1])%2) % 3
	o := Order{Day: day, ResA: a, QtyA: int64(20 + 5*(int(h[2])%9)), ResB: b, QtyB: int64(10 + 5*(int(h[3])%5))}
	o.Reward = 5 + (o.QtyA*repPerUnit[a]+o.QtyB*repPerUnit[b])/5
	return o
}

func innkeeperLine(day int64) string {
	switch day % 5 {
	case 0:
		return "Busy night ahead. The cellar's half empty!"
	case 1:
		return "Travellers from the coast are coming through."
	case 2:
		return "The roof leaks again. Could use a hand."
	case 3:
		return "Harvest feast tomorrow, and I'm short on everything."
	default:
		return "A bard's in town. Folk will want a warm meal."
	}
}

func fillersOn(day int64) []address {
	if orderDay != day {
		return nil
	}
	return orderFillers
}

// FillOrder delivers today's tavern order.
func FillOrder(cur realm) {
	v := mustVillager(caller())
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	if !hasBuilt(Tavern) {
		panic("Hearthstead has no tavern yet")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if countNear(Tavern, v.X, v.Y, 3) == 0 {
		panic("stand within 3 tiles of a tavern to deliver")
	}
	o := orderFor(dayOf(now))
	if orderDay != o.Day {
		orderDay = o.Day
		orderFillers = nil
	}
	for _, a := range orderFillers {
		if a == v.Addr {
			panic("you already filled today's order")
		}
	}
	if len(orderFillers) >= OrderWinners {
		panic("today's order is filled; a new one comes at 00:00 UTC")
	}
	if v.Res[o.ResA] < o.QtyA || v.Res[o.ResB] < o.QtyB {
		panic("you do not have enough for today's order")
	}
	v.Res[o.ResA] -= o.QtyA
	v.Res[o.ResB] -= o.QtyB
	v.Res[Gold] += o.Reward
	addRep(v, OrderRep)
	v.TavernDays++
	orderFillers = append(orderFillers, v.Addr)
	chain.Emit("FillOrder", "villager", v.Addr.String(), "day", strconv.FormatInt(o.Day, 10))
}
