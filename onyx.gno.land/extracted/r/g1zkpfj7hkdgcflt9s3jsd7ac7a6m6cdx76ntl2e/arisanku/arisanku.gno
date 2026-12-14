// Package arisanku is ArisanKu: a transparent rotating-savings circle
// ("arisan") realm, built for the Gnome Tavern hackathon on Gno.land.
//
// Arisan is how millions of Indonesians already save together: a group
// contributes a fixed amount each round, and each round one member takes
// the whole pot, until everyone has had a turn. Today one organizer holds
// the money and the notebook; disputes and "who already got paid?"
// arguments are common. ArisanKu puts the roster, contribution ledger,
// payout order and round state on-chain: no organizer custody of the
// record, every member can audit every round.
//
// Payout order is join order (the classic arisan variant): fixed at Start,
// fully deterministic and auditable. Contributions are escrowed in the
// realm; ClaimPot pays the full pot to that round's member once everyone
// has contributed. If a circle stalls before completion, the creator can
// cancel an un-started circle, or any member can trigger refunds of the
// current round's contributions after cancellation by the creator.
package arisanku

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

type member struct {
	addr    address
	paidOut bool
}

type circle struct {
	id           int
	name         string
	creator      address
	contribution int64 // ugnot per member per round
	maxMembers   int
	members      []member
	started      bool
	round        int // 0-based; payout goes to members[round]
	paid         map[address]bool
	completed    bool
	cancelled    bool
}

var (
	circles      []*circle
	completedCnt int
	paidOutVol   int64
)

// CreateCircle registers a new arisan circle; creator takes the first seat.
func CreateCircle(cur realm, name string, contribution int64, maxMembers int) int {
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 80 {
		panic("name must be 1-80 chars")
	}
	if contribution <= 0 {
		panic("contribution must be positive")
	}
	if maxMembers < 3 || maxMembers > 50 {
		panic("members must be 3-50")
	}
	c := &circle{
		id:           len(circles) + 1,
		name:         name,
		creator:      cur.Previous().Address(),
		contribution: contribution,
		maxMembers:   maxMembers,
		members:      []member{{addr: cur.Previous().Address()}},
		paid:         map[address]bool{},
	}
	circles = append(circles, c)
	return c.id
}

// JoinCircle takes a seat. One seat per address; joining closes at Start.
func JoinCircle(cur realm, id int) {
	c := mustCircle(id)
	caller := cur.Previous().Address()
	if c.started || c.cancelled {
		panic("joining is closed")
	}
	if len(c.members) >= c.maxMembers {
		panic("circle is full")
	}
	if isMember(c, caller) {
		panic("already a member")
	}
	c.members = append(c.members, member{addr: caller})
}

// StartCircle locks the roster (creator only, at least 3 members).
// Payout order = join order, fixed and auditable from this moment.
func StartCircle(cur realm, id int) {
	c := mustCircle(id)
	if cur.Previous().Address() != c.creator {
		panic("only the creator can start")
	}
	if c.started || c.cancelled {
		panic("already started or cancelled")
	}
	if len(c.members) < 3 {
		panic("need at least 3 members")
	}
	c.started = true
}

// Contribute records this round's contribution. Send exactly the
// contribution amount in ugnot with the call; it stays escrowed in the
// realm until the pot is claimed.
func Contribute(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	c := mustCircle(id)
	caller := cur.Previous().Address()
	if !c.started || c.completed || c.cancelled {
		panic("circle is not in an active round")
	}
	if !isMember(c, caller) {
		panic("not a member")
	}
	if c.paid[caller] {
		panic("already contributed this round")
	}
	if sentUgnot() != c.contribution {
		panic("send exactly the contribution amount")
	}
	c.paid[caller] = true
}

// ClaimPot pays the full pot to this round's member once everyone has
// contributed, then advances the rotation. The last claim completes
// the circle: everyone has received exactly one pot.
func ClaimPot(cur realm, id int) {
	c := mustCircle(id)
	caller := cur.Previous().Address()
	if !c.started || c.completed || c.cancelled {
		panic("circle is not in an active round")
	}
	if c.members[c.round].addr != caller {
		panic("not your round")
	}
	if len(c.paid) != len(c.members) {
		panic("waiting for all contributions")
	}
	pot := c.contribution * int64(len(c.members))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", pot)))
	c.members[c.round].paidOut = true
	paidOutVol += pot
	c.paid = map[address]bool{}
	c.round++
	if c.round >= len(c.members) {
		c.completed = true
		completedCnt++
	}
}

// CancelCircle lets the creator abort before completion. Contributions
// escrowed in the current (unclaimed) round are refunded to their
// contributors. Rounds already paid out are final, as in a real arisan.
func CancelCircle(cur realm, id int) {
	c := mustCircle(id)
	if cur.Previous().Address() != c.creator {
		panic("only the creator can cancel")
	}
	if c.completed || c.cancelled {
		panic("circle already finished")
	}
	c.cancelled = true
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, m := range c.members {
		if c.paid[m.addr] {
			b.SendCoins(cur.Address(), m.addr, chain.NewCoins(chain.NewCoin("ugnot", c.contribution)))
		}
	}
	c.paid = map[address]bool{}
}

// CircleInfo returns a one-line summary, handy for scripts/agents.
func CircleInfo(id int) string {
	c := mustCircle(id)
	st := "open"
	if c.cancelled {
		st = "cancelled"
	} else if c.completed {
		st = "completed"
	} else if c.started {
		st = "active"
	}
	return "circle=" + strconv.Itoa(c.id) + " status=" + st +
		" name=" + c.name +
		" members=" + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.maxMembers) +
		" contribution=" + strconv.FormatInt(c.contribution, 10) +
		" round=" + strconv.Itoa(c.round+1) +
		" paidThisRound=" + strconv.Itoa(len(c.paid))
}

// Stats returns realm-wide counters.
func Stats() string {
	return "circles=" + strconv.Itoa(len(circles)) +
		" completed=" + strconv.Itoa(completedCnt) +
		" paidOutUgnot=" + strconv.FormatInt(paidOutVol, 10)
}

func mustCircle(id int) *circle {
	if id < 1 || id > len(circles) {
		panic("no such circle")
	}
	return circles[id-1]
}

func isMember(c *circle, a address) bool {
	for _, m := range c.members {
		if m.addr == a {
			return true
		}
	}
	return false
}

func sentUgnot() int64 {
	var sum int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != "ugnot" {
			panic("only ugnot accepted")
		}
		sum += c.Amount
	}
	return sum
}

// Render shows all circles, or one circle when path is its id.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 1 || id > len(circles) {
			return "# ArisanKu\n\nNo such circle. [Back to all circles](.)\n"
		}
		return renderCircle(circles[id-1])
	}
	var sb strings.Builder
	sb.WriteString("# ArisanKu — rotating savings, on-chain\n\n")
	sb.WriteString("An arisan circle contributes together every round; each round one member ")
	sb.WriteString("takes the whole pot, in fixed join order, until everyone has received. ")
	sb.WriteString("Roster, ledger and payout history live in this realm — no organizer notebook.\n\n")
	sb.WriteString("**Circles:** " + strconv.Itoa(len(circles)) +
		" · **Completed:** " + strconv.Itoa(completedCnt) +
		" · **Paid out:** " + gnot(paidOutVol) + "\n\n")
	if len(circles) == 0 {
		sb.WriteString("_No circles yet. Create the first one!_\n\n")
	} else {
		sb.WriteString("| # | Circle | Members | Per round | Round | Status |\n")
		sb.WriteString("|---|--------|---------|-----------|-------|--------|\n")
		for _, c := range circles {
			st := "open for joining"
			if c.cancelled {
				st = "cancelled"
			} else if c.completed {
				st = "completed"
			} else if c.started {
				st = "round " + strconv.Itoa(c.round+1) + "/" + strconv.Itoa(len(c.members))
			}
			sb.WriteString("| " + strconv.Itoa(c.id) +
				" | [" + c.name + "](" + strconv.Itoa(c.id) + ")" +
				" | " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.maxMembers) +
				" | " + gnot(c.contribution) +
				" | " + strconv.Itoa(c.round+1) +
				" | " + st + " |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("## How to play (testnet Onyx)\n\n")
	sb.WriteString("```\n# create a circle: 0.1 GNOT per member per round, up to 5 members\n")
	sb.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1zkpfj7hkdgcflt9s3jsd7ac7a6m6cdx76ntl2e/arisanku\" -func CreateCircle \\\n")
	sb.WriteString("  -args \"Arisan RT 04\" -args 100000 -args 5 \\\n")
	sb.WriteString("  -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 \\\n")
	sb.WriteString("  -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n")
	sb.WriteString("# join, start (creator), contribute each round, claim your pot\n")
	sb.WriteString("#   -func JoinCircle -args 1\n#   -func StartCircle -args 1\n")
	sb.WriteString("#   -func Contribute -args 1 -send 100000ugnot\n#   -func ClaimPot -args 1\n```\n\n")
	sb.WriteString("Built for the Gnome Tavern hackathon. Testnet only — GNOT here has no monetary value.\n")
	return sb.String()
}

func renderCircle(c *circle) string {
	var sb strings.Builder
	sb.WriteString("# Circle " + strconv.Itoa(c.id) + " — " + c.name + "\n\n")
	sb.WriteString("- **Contribution per round:** " + gnot(c.contribution) + "\n")
	sb.WriteString("- **Members:** " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.maxMembers) + "\n")
	if c.completed {
		sb.WriteString("- **Status:** completed — everyone has received the pot\n")
	} else if c.cancelled {
		sb.WriteString("- **Status:** cancelled — current-round contributions refunded\n")
	} else if c.started {
		sb.WriteString("- **Round:** " + strconv.Itoa(c.round+1) + " of " + strconv.Itoa(len(c.members)) + "\n")
		sb.WriteString("- **Paid this round:** " + strconv.Itoa(len(c.paid)) + "/" + strconv.Itoa(len(c.members)) + "\n")
		sb.WriteString("- **Next pot goes to:** `" + string(c.members[c.round].addr) + "`\n")
	} else {
		sb.WriteString("- **Status:** open for joining\n")
	}
	sb.WriteString("\n| # | Member | Received pot | Paid this round |\n|---|--------|--------------|-----------------|\n")
	for i, m := range c.members {
		po := "no"
		if m.paidOut {
			po = "yes"
		}
		pr := "no"
		if c.paid[m.addr] {
			pr = "yes"
		}
		sb.WriteString("| " + strconv.Itoa(i+1) + " | `" + string(m.addr) + "` | " + po + " | " + pr + " |\n")
	}
	sb.WriteString("\n[Back to all circles](.)\n")
	return sb.String()
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}
