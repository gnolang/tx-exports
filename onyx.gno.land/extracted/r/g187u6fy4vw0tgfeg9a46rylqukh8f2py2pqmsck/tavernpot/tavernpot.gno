// Tavern Pot — community crowdfunding pots on Gno.land.
// Create a pot with a goal and deadline, gather GNOT contributions,
// claim when the goal is met, or donors refund after the deadline.
package tavernpot

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Pot struct {
	ID       int
	Creator  address
	Title    string
	Goal     int64 // ugnot
	Raised   int64 // ugnot
	Deadline time.Time
	Claimed  bool
	Donors   *avl.Tree // address string -> int64 amount
}

var (
	pots   = avl.NewTree()
	nextID = 1
)

// CreatePot opens a new pot. goal is in ugnot, durationDays from now.
func CreatePot(cur realm, title string, goal int64, durationDays int64) int {
	if title == "" {
		panic("title required")
	}
	if goal <= 0 {
		panic("goal must be positive")
	}
	if durationDays <= 0 {
		panic("duration must be positive")
	}
	id := nextID
	nextID++
	pot := &Pot{
		ID:       id,
		Creator:  cur.Previous().Address(),
		Title:    title,
		Goal:     goal,
		Deadline: time.Now().Add(time.Duration(durationDays) * 24 * time.Hour),
		Donors:   avl.NewTree(),
	}
	pots.Set(strconv.Itoa(id), pot)
	return id
}

// Contribute adds the sent ugnot to a pot. Only direct user calls are
// accepted so OriginSend describes coins that really landed here.
func Contribute(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	pot := getPot(id)
	if pot.Claimed {
		panic("pot closed")
	}
	if time.Now().After(pot.Deadline) {
		panic("deadline passed")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("send ugnot to contribute")
	}
	caller := cur.Previous().Address().String()
	prev := int64(0)
	if v := pot.Donors.Get(caller); v != nil {
		prev = v.(int64)
	}
	pot.Donors.Set(caller, prev+amount)
	pot.Raised += amount
}

// Claim pays the creator once the goal is reached.
func Claim(cur realm, id int) {
	pot := getPot(id)
	if cur.Previous().Address() != pot.Creator {
		panic("only creator can claim")
	}
	if pot.Claimed {
		panic("already claimed")
	}
	if pot.Raised < pot.Goal {
		panic("goal not reached")
	}
	pot.Claimed = true
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), pot.Creator,
		chain.Coins{chain.NewCoin("ugnot", pot.Raised)})
}

// Refund returns a donor's contribution if the deadline passed
// without reaching the goal.
func Refund(cur realm, id int) {
	pot := getPot(id)
	if pot.Claimed {
		panic("already claimed")
	}
	if !time.Now().After(pot.Deadline) {
		panic("deadline not passed yet")
	}
	if pot.Raised >= pot.Goal {
		panic("goal reached, creator can claim")
	}
	caller := cur.Previous().Address()
	v := pot.Donors.Get(caller.String())
	if v == nil {
		panic("no contribution from caller")
	}
	amount := v.(int64)
	pot.Donors.Remove(caller.String())
	pot.Raised -= amount
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), caller,
		chain.Coins{chain.NewCoin("ugnot", amount)})
}

func getPot(id int) *Pot {
	v := pots.Get(strconv.Itoa(id))
	if v == nil {
		panic("pot not found")
	}
	return v.(*Pot)
}

// Render lists all pots as Markdown for gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Pot\n\n")
	b.WriteString("Community crowdfunding pots on Gno.land. ")
	b.WriteString("Create a pot, gather GNOT, claim when the goal is met — ")
	b.WriteString("or donors refund after the deadline.\n\n")
	if pots.Size() == 0 {
		b.WriteString("_No pots yet. Create the first one!_\n")
		return b.String()
	}
	pots.Iterate("", "", func(key string, value any) bool {
		pot := value.(*Pot)
		status := "open"
		if pot.Claimed {
			status = "claimed"
		} else if pot.Raised >= pot.Goal {
			status = "goal reached"
		} else if time.Now().After(pot.Deadline) {
			status = "expired (refund open)"
		}
		b.WriteString(ufmt.Sprintf("## #%d %s\n\n", pot.ID, pot.Title))
		b.WriteString(ufmt.Sprintf("- Creator: `%s`\n", pot.Creator.String()))
		b.WriteString(ufmt.Sprintf("- Raised: %d / %d ugnot\n", pot.Raised, pot.Goal))
		b.WriteString(ufmt.Sprintf("- Status: %s\n\n", status))
		return false
	})
	return b.String()
}
