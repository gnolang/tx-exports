// Potluck — a rotating savings circle (a "gye") that lives in one realm.
//
// A small group agrees on a fixed contribution per round. Every round each
// member pays the same amount, the realm holds the coins, and as soon as the
// round is covered the whole round's coins go to the one member whose turn it
// is. Everyone receives the pot exactly once. The realm never lends, never
// takes a fee, and cannot move coins except along that schedule, so the only
// thing a member has to trust is the code they can read here.
//
// Coins are push-only on Gno: a realm cannot pull from a wallet. So paying is
// a `maketx call` with coins attached, and the realm reads the envelope with
// unsafe.OriginSend(). The realm pays out from its own address with a
// BankerTypeRealmSend banker.
package potluck

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	denom = "ugnot"

	statusOpen   = "open"
	statusActive = "active"
	statusDone   = "done"

	minMembers = 2
	maxMembers = 12
	maxNameLen = 60
	maxMisses  = 2
)

// Member is one seat in a pot.
type Member struct {
	Addr     address
	Joined   bool
	Paid     map[string]bool // round number (decimal string) -> paid
	Missed   int
	Received bool
	Out      bool // dropped after maxMisses misses: keeps paying nothing, receives nothing
}

// Pot is one savings circle.
type Pot struct {
	ID        uint64
	Name      string
	Creator   address
	Amount    int64 // ugnot each member pays each round
	Members   []*Member
	Order     []address // payout rotation, fixed when the pot starts
	Round     int
	Status    string
	CreatedAt int64 // block height at creation
	Log       []string
}

var (
	pots   []*Pot
	nextID uint64 = 1
)

// ---------------------------------------------------------------- create

// Create opens a pot and seats the caller together with the invited members.
// The caller counts as joined; the pot starts by itself once every invited
// member has called Join.
//
// Members are variadic so that a plain `maketx call` can seat them: the chain
// converts each call argument into one value of the parameter's type, and a
// []address cannot be expressed as a single argument.
func Create(cur realm, name string, amount int64, members ...address) uint64 {
	runtime.AssertOriginCall()

	caller := cur.Previous().Address()
	name = strings.TrimSpace(name)

	require(len(name) > 0, "pot name is empty")
	require(len(name) <= maxNameLen, "pot name is longer than 60 characters")
	require(amount > 0, "contribution must be greater than zero")
	require(amount >= 1_000, "contribution must be at least 1000 ugnot")
	require(amount <= 1_000_000_000, "contribution must be at most 1000000000 ugnot")
	require(len(members) >= minMembers, "a pot needs at least 2 members")
	require(len(members) <= maxMembers, "a pot can hold at most 12 members")

	seats := []*Member{}
	seen := map[string]bool{}
	hasCreator := false

	for _, m := range members {
		key := m.String()
		require(!isZeroAddr(m), "member address is empty")
		require(!seen[key], "member addresses must be unique")
		seen[key] = true
		seats = append(seats, &Member{
			Addr:   m,
			Joined: key == caller.String(),
			Paid:   map[string]bool{},
		})
		if key == caller.String() {
			hasCreator = true
		}
	}
	require(hasCreator, "the creator must be one of the members")

	p := &Pot{
		ID:        nextID,
		Name:      name,
		Creator:   caller,
		Amount:    amount,
		Members:   seats,
		Round:     0,
		Status:    statusOpen,
		CreatedAt: runtime.ChainHeight(),
		Log:       []string{},
	}
	nextID++
	pots = append(pots, p)

	p.log("pot created by " + shortAddr(caller) + " with " + strconv.Itoa(len(seats)) + " seats")
	chain.Emit("PotCreated",
		"id", strconv.FormatUint(p.ID, 10),
		"creator", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"members", strconv.Itoa(len(seats)),
	)

	maybeStart(cur, p)
	return p.ID
}

// Join accepts a seat. The last invited member to join starts the pot.
func Join(cur realm, id uint64) {
	runtime.AssertOriginCall()

	p := potByID(id)
	require(p.Status == statusOpen, "this pot is not open for joining")

	caller := cur.Previous().Address()
	m := memberOf(p, caller)
	require(m != nil, "only invited addresses can join this pot")
	require(!m.Joined, "this address already joined")

	m.Joined = true
	p.log(shortAddr(caller) + " joined")

	maybeStart(cur, p)
}

// maybeStart sets the rotation once every seat is filled.
func maybeStart(cur realm, p *Pot) {
	if p.Status != statusOpen {
		return
	}
	for _, m := range p.Members {
		if !m.Joined {
			return
		}
	}

	order := []address{}
	for _, m := range p.Members {
		order = append(order, m.Addr)
	}
	// Rotate by block height so the first receiver is not simply the creator.
	shift := int(runtime.ChainHeight() % int64(len(order)))
	p.Order = append(order[shift:], order[:shift]...)
	p.Status = statusActive
	p.Round = 1

	p.log("started — first pot goes to " + shortAddr(p.Order[0]))
	chain.Emit("PotStarted",
		"id", strconv.FormatUint(p.ID, 10),
		"rounds", strconv.Itoa(len(p.Order)),
		"first_receiver", p.Order[0].String(),
	)
}

// ---------------------------------------------------------------- pay

// Pay pays this round's contribution for the caller. Attach exactly the pot's
// amount in ugnot: `gnokey maketx call -send "<amount>ugnot" ...`.
func Pay(cur realm, id uint64) {
	runtime.AssertOriginCall()

	p := potByID(id)
	require(p.Status == statusActive, "this pot is not running")

	sent := unsafe.OriginSend().AmountOf(denom)
	require(sent == p.Amount, "attach exactly the round contribution: "+strconv.FormatInt(p.Amount, 10)+" ugnot")

	caller := cur.Previous().Address()
	m := memberOf(p, caller)
	require(m != nil, "only members can pay into this pot")
	require(m.Joined, "this address has not joined the pot")
	require(!m.Out, "this seat was dropped after missing two rounds")
	require(!m.Paid[roundKey(p.Round)], "this round is already paid for this address")

	m.Paid[roundKey(p.Round)] = true
	p.log(shortAddr(caller) + " paid round " + strconv.Itoa(p.Round))

	chain.Emit("PotPaid",
		"id", strconv.FormatUint(p.ID, 10),
		"round", strconv.Itoa(p.Round),
		"payer", caller.String(),
		"amount", strconv.FormatInt(sent, 10),
	)

	if paidCount(p, p.Round) == requiredPayers(p) {
		settle(cur, p)
	}
}

// CloseRound ends a round that is not fully paid. The creator calls it once
// the members who will pay have paid: the collected coins still go to this
// round's receiver, and every member who did not pay takes a miss.
func CloseRound(cur realm, id uint64) {
	runtime.AssertOriginCall()

	p := potByID(id)
	require(p.Status == statusActive, "this pot is not running")
	require(cur.Previous().Address().String() == p.Creator.String(), "only the creator can close a round")
	require(paidCount(p, p.Round) > 0, "nobody has paid this round yet")

	settle(cur, p)
}

// settle pays the round's coins to the next member in the rotation and moves
// the pot to the following round.
func settle(cur realm, p *Pot) {
	collected := p.Amount * int64(paidCount(p, p.Round))
	receiver := nextReceiver(p)

	if receiver != nil && collected > 0 {
		send := chain.Coins{{denom, collected}}
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), receiver.Addr, send)
		receiver.Received = true

		p.log("round " + strconv.Itoa(p.Round) + ": " + strconv.FormatInt(collected, 10) + " ugnot to " + shortAddr(receiver.Addr))
		chain.Emit("PotPaidOut",
			"id", strconv.FormatUint(p.ID, 10),
			"round", strconv.Itoa(p.Round),
			"receiver", receiver.Addr.String(),
			"amount", strconv.FormatInt(collected, 10),
		)
	}

	// Misses are counted for everyone who was able to pay and did not.
	for _, m := range p.Members {
		if m.Out || m.Paid[roundKey(p.Round)] {
			continue
		}
		m.Missed++
		p.log(shortAddr(m.Addr) + " missed round " + strconv.Itoa(p.Round))
		if m.Missed >= maxMisses {
			m.Out = true
			p.log(shortAddr(m.Addr) + " dropped from the circle after two misses")
			chain.Emit("PotMemberDropped", "id", strconv.FormatUint(p.ID, 10), "member", m.Addr.String())
		}
	}

	p.Round++

	if nextReceiver(p) == nil {
		p.Status = statusDone
		p.log("finished — every member has received the pot once")
		chain.Emit("PotFinished", "id", strconv.FormatUint(p.ID, 10))
	}
}

// ---------------------------------------------------------------- queries

// potByID returns the pot or aborts.
func potByID(id uint64) *Pot {
	require(id > 0 && int(id) <= len(pots), "no such pot")
	return pots[int(id)-1]
}

// memberOf finds a seat by address, or nil.
func memberOf(p *Pot, addr address) *Member {
	key := addr.String()
	for _, m := range p.Members {
		if m.Addr.String() == key {
			return m
		}
	}
	return nil
}

// nextReceiver is the first member in the rotation who neither received nor
// was dropped.
func nextReceiver(p *Pot) *Member {
	for _, addr := range p.Order {
		m := memberOf(p, addr)
		if m == nil || m.Received || m.Out {
			continue
		}
		return m
	}
	return nil
}

// requiredPayers counts the seats that still must pay each round.
func requiredPayers(p *Pot) int {
	n := 0
	for _, m := range p.Members {
		if m.Joined && !m.Out {
			n++
		}
	}
	return n
}

// paidCount counts payments recorded for a round.
func paidCount(p *Pot, round int) int {
	key := roundKey(round)
	n := 0
	for _, m := range p.Members {
		if m.Paid[key] {
			n++
		}
	}
	return n
}

func roundKey(round int) string {
	return "r" + strconv.Itoa(round)
}

func isZeroAddr(a address) bool {
	return a.String() == ""
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

// log records a line for the pot's activity feed (last 20 kept).
func (p *Pot) log(line string) {
	p.Log = append(p.Log, line)
	if len(p.Log) > 20 {
		p.Log = p.Log[len(p.Log)-20:]
	}
}

// ---------------------------------------------------------------- render

// Render draws the pot list, one pot, or the how-to page.
func Render(path string) string {
	path = strings.Trim(path, "/")

	switch {
	case path == "" || path == "potlucks":
		return renderHome()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "pot/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "pot/"), 10, 64)
		if err != nil || id == 0 || int(id) > len(pots) {
			return "# Pot not found\n\n[Back to all pots](/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck)\n"
		}
		return renderPot(pots[int(id)-1])
	}
	return "# Not found\n\n[Back to all pots](/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck)"
}

func renderHome() string {
	var b strings.Builder

	b.WriteString("# Potluck\n\n")
	b.WriteString("A rotating savings circle on Gno.land. A small group fixes a contribution, ")
	b.WriteString("every round the members pay it, and the whole round goes to one member — ")
	b.WriteString("until everyone has had a turn. No organiser holds the money: the realm does, ")
	b.WriteString("and it can only pay the member whose turn it is.\n\n")

	if len(pots) == 0 {
		b.WriteString("No pots yet. Open the first one:\n\n")
	} else {
		b.WriteString("## Open pots\n\n")
		b.WriteString("| # | Pot | Status | Round | Each pays | Seats | Received |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		for _, p := range pots {
			b.WriteString("| " + strconv.FormatUint(p.ID, 10))
			b.WriteString(" | [" + p.Name + "](/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck:pot/" + strconv.FormatUint(p.ID, 10) + ")")
			b.WriteString(" | " + p.Status)
			b.WriteString(" | " + roundLabel(p))
			b.WriteString(" | " + gnot(p.Amount))
			b.WriteString(" | " + strconv.Itoa(joinedCount(p)) + "/" + strconv.Itoa(len(p.Members)))
			b.WriteString(" | " + strconv.Itoa(receivedCount(p)) + "/" + strconv.Itoa(len(p.Members)))
			b.WriteString(" |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Start a new pot\n\n")
	b.WriteString("```\ngnokey maketx call --pkgpath \"gno.land/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck\" \\\n")
	b.WriteString("  --func \"Create\" --args \"Friday circle\" --args \"1000000\" \\\n")
	b.WriteString("  --args \"g1you...\" --args \"g1friend...\" ... \n```\n\n")
	b.WriteString("Then each invited member calls `Join` with the pot id. The pot starts by itself when the last seat is filled. ")
	b.WriteString("[How it works](/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck:help)\n")

	return b.String()
}

func renderHelp() string {
	var b strings.Builder

	b.WriteString("# How Potluck works\n\n")
	b.WriteString("1. **Create(id)** — the creator seats 2 to 12 addresses (itself included) and fixes the contribution in ugnot.\n")
	b.WriteString("2. **Join(id)** — each invited address accepts. When the last seat is filled the pot starts and the payout order is fixed.\n")
	b.WriteString("3. **Pay(id)** — call with exactly the contribution attached as coins. When every active seat has paid, the realm immediately sends the round's coins to the member whose turn it is.\n")
	b.WriteString("4. **CloseRound(id)** — the creator can end a round that will not be fully paid. The receiver still gets what was collected, and every member who did not pay takes a miss.\n\n")
	b.WriteString("Two misses drop a seat: it stops paying and stops receiving. Nobody can be added to a pot after it starts.\n\n")
	b.WriteString("## Commands\n\n")
	b.WriteString("```\n# pay one round\ngnokey maketx call -pkgpath gno.land/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck \\\n")
	b.WriteString("  -func Pay -args 1 -send 1000000ugnot -gas-fee 1000000ugnot -gas-wanted 2000000 <key>\n\n")
	b.WriteString("# check a pot\ngnokey query vm/qrender -data \"gno.land/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck:pot/1\"\n```\n\n")
	b.WriteString("## Why the realm cannot run away with the pot\n\n")
	b.WriteString("Coins move only in `settle`, only to the member returned by the rotation, and only for the amount that was paid in that round. ")
	b.WriteString("There is no withdraw, no fee and no admin key.\n")

	return b.String()
}

func renderPot(p *Pot) string {
	var b strings.Builder

	b.WriteString("# " + p.Name + "\n\n")
	b.WriteString("*Pot #" + strconv.FormatUint(p.ID, 10) + " · " + p.Status + " · created at block " + strconv.FormatInt(p.CreatedAt, 10) + "*\n\n")

	if p.Status == statusActive && nextReceiver(p) != nil {
		b.WriteString("**" + roundLabel(p) + "** — this round's pot goes to `" + shortAddr(nextReceiver(p).Addr) + "`\n\n")
	} else if p.Status == statusDone {
		b.WriteString("**Finished.** Every member received the pot once.\n\n")
	} else if p.Status == statusOpen {
		b.WriteString("Waiting for " + strconv.Itoa(requiredPayers(p)) + " more member(s) to join.\n\n")
	}

	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Each pays | " + gnot(p.Amount) + " per round |\n")
	b.WriteString("| Seats | " + strconv.Itoa(len(p.Members)) + " |\n")
	b.WriteString("| Round | " + roundLabel(p) + " |\n")
	if p.Status == statusDone {
		b.WriteString("| Collected this round | — (finished) |\n")
	} else {
		b.WriteString("| Collected this round | " + gnot(int64(paidCount(p, p.Round))*p.Amount) + " of " + gnot(int64(requiredPayers(p))*p.Amount) + " |\n")
	}
	b.WriteString("| Realm balance | " + gnot(balanceOf()) + " |\n\n")

	b.WriteString("## Members\n\n")
	b.WriteString("| Member | Seated | Paid this round | Misses | Received |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, m := range p.Members {
		paidMark := "—"
		if p.Status == statusActive {
			if m.Paid[roundKey(p.Round)] {
				paidMark = "paid"
			} else if m.Joined && !m.Out {
				paidMark = "waiting"
			}
		}
		b.WriteString("| `" + shortAddr(m.Addr) + "`")
		b.WriteString(" | " + yesNo(m.Joined))
		b.WriteString(" | " + paidMark)
		b.WriteString(" | " + strconv.Itoa(m.Missed))
		b.WriteString(" | " + yesNo(m.Received) + " |\n")
	}
	b.WriteString("\n")

	if p.Status == statusActive {
		b.WriteString("## Pay this round\n\n")
		b.WriteString("```\ngnokey maketx call -pkgpath gno.land/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck \\\n")
		b.WriteString("  -func Pay -args " + strconv.FormatUint(p.ID, 10) + " -send " + strconv.FormatInt(p.Amount, 10) + "ugnot \\\n")
		b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 20000000 <your-key>\n```\n\n")
		b.WriteString("If the round cannot be fully paid, the creator can end it with `CloseRound`.\n\n")
	}

	if len(p.Log) > 0 {
		b.WriteString("## Activity\n\n")
		for i := len(p.Log) - 1; i >= 0; i-- {
			b.WriteString("- " + p.Log[i] + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("[All pots](/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck)\n")
	return b.String()
}

func roundLabel(p *Pot) string {
	if p.Status == statusOpen {
		return "not started"
	}
	if p.Status == statusDone {
		// The counter has advanced past the last round; show the rounds played.
		return strconv.Itoa(len(p.Order)) + "/" + strconv.Itoa(len(p.Order))
	}
	return strconv.Itoa(p.Round) + "/" + strconv.Itoa(len(p.Order))
}

func joinedCount(p *Pot) int {
	n := 0
	for _, m := range p.Members {
		if m.Joined {
			n++
		}
	}
	return n
}

func receivedCount(p *Pot) int {
	n := 0
	for _, m := range p.Members {
		if m.Received {
			n++
		}
	}
	return n
}

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

// gnot prints ugnot in a readable form (1 GNOT = 1,000,000 ugnot).
func gnot(amount int64) string {
	if amount == 0 {
		return "0 GNOT"
	}
	whole := amount / 1_000_000
	frac := amount % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

// balanceOf is what the realm currently holds (read-only banker, no authority).
func balanceOf() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress("gno.land/r/g1edtfn9ycj7h2du6mzwxen7w322fc3zwy2an8pm/potluck"), denom)
}
