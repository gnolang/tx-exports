// Package goaljar is GoalJar: target-based group savings jars on Gno.land.
//
// Anyone can open a jar with a savings target and a deadline. Anyone can
// contribute testnet GNOT, which the realm holds in escrow. If the target
// is reached, the jar owner withdraws the full amount. If the deadline
// passes and the target was missed, every contributor refunds their own
// contribution. No token, no fees, no admin key: the realm is only the
// escrow and the public record.
//
// Built for the Gnome Tavern Hackathon (Gno.land / DoraHacks).
// Independent entry, not affiliated with Gno.land or DoraHacks.
//
// All-or-nothing enforced saving: fund the goal together or every
// saver refunds their own share. Public progress + leaderboard.
package goaljar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const denom = "ugnot"

type Contribution struct {
	From   address
	Amount int64
	Paid   bool // refunded (failed jar) — withdraw pays the owner once instead
}

type Jar struct {
	ID       int
	Owner    address
	Title    string
	Target   int64 // ugnot
	Deadline int64 // unix seconds
	Raised   int64 // ugnot currently escrowed for this jar
	Closed   bool  // owner withdrew after target reached
	Contribs []Contribution
}

var (
	jars   []*Jar
	nextID int = 1
)

// CreateJar opens a new savings jar and returns its ID.
func CreateJar(cur realm, title string, targetUgnot int64, deadlineUnix int64) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 80 || strings.Contains(title, "\n") || strings.Contains(title, "\r") {
		panic("goaljar: title must be 1-80 characters")
	}
	if targetUgnot <= 0 {
		panic("goaljar: target must be positive ugnot")
	}
	if deadlineUnix <= time.Now().Unix() {
		panic("goaljar: deadline must be in the future")
	}
	jar := &Jar{
		ID:       nextID,
		Owner:    cur.Previous().Address(),
		Title:    title,
		Target:   targetUgnot,
		Deadline: deadlineUnix,
	}
	nextID++
	jars = append(jars, jar)
	chain.Emit("JarCreated", "jar", strconv.Itoa(jar.ID), "owner", string(jar.Owner), "target", strconv.FormatInt(targetUgnot, 10))
	return jar.ID
}

// Contribute adds the attached ugnot (gnokey -send / Adena) to a jar.
// Returns the jar's new raised total.
func Contribute(cur realm, jarID int) int64 {
	jar := mustJar(jarID)
	if jar.Closed {
		panic("goaljar: jar already closed")
	}
	if time.Now().Unix() > jar.Deadline {
		panic("goaljar: deadline passed, contributions closed")
	}
	// Payable-entrypoint guard: only a direct user call guarantees the
	// -send envelope actually landed at this realm.
	if !cur.Previous().IsUserCall() {
		panic("goaljar: contribute must be a direct user call with -send")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("goaljar: attach exactly one positive ugnot amount")
	}
	amount := sent[0].Amount
	from := cur.Previous().Address()
	for i := range jar.Contribs {
		if jar.Contribs[i].From == from && !jar.Contribs[i].Paid {
			jar.Contribs[i].Amount += amount
			jar.Raised += amount
			chain.Emit("Contributed", "jar", strconv.Itoa(jar.ID), "from", string(from), "amount", strconv.FormatInt(amount, 10))
			return jar.Raised
		}
	}
	jar.Contribs = append(jar.Contribs, Contribution{From: from, Amount: amount})
	jar.Raised += amount
	chain.Emit("Contributed", "jar", strconv.Itoa(jar.ID), "from", string(from), "amount", strconv.FormatInt(amount, 10))
	return jar.Raised
}

// Withdraw pays the full escrow to the owner once the target is reached.
func Withdraw(cur realm, jarID int) int64 {
	jar := mustJar(jarID)
	if cur.Previous().Address() != jar.Owner {
		panic("goaljar: only the jar owner can withdraw")
	}
	if jar.Closed {
		panic("goaljar: jar already closed")
	}
	if jar.Raised < jar.Target {
		panic("goaljar: target not reached yet")
	}
	amount := jar.Raised
	jar.Raised = 0
	jar.Closed = true
	chain.Emit("Withdrawn", "jar", strconv.Itoa(jar.ID), "owner", string(jar.Owner), "amount", strconv.FormatInt(amount, 10))
	pay(cur, jar.Owner, amount)
	return amount
}

// Refund returns the caller's own contribution when the deadline passed
// and the target was missed. Each contributor can refund exactly once.
func Refund(cur realm, jarID int) int64 {
	jar := mustJar(jarID)
	if jar.Closed {
		panic("goaljar: jar already closed")
	}
	if time.Now().Unix() <= jar.Deadline {
		panic("goaljar: deadline not passed yet")
	}
	if jar.Raised >= jar.Target {
		panic("goaljar: target was reached, owner withdraws instead")
	}
	from := cur.Previous().Address()
	for i := range jar.Contribs {
		c := &jar.Contribs[i]
		if c.From == from && !c.Paid && c.Amount > 0 {
			amount := c.Amount
			c.Paid = true
			c.Amount = 0
			jar.Raised -= amount
			chain.Emit("Refunded", "jar", strconv.Itoa(jar.ID), "from", string(from), "amount", strconv.FormatInt(amount, 10))
			pay(cur, from, amount)
			return amount
		}
	}
	panic("goaljar: nothing to refund for this address")
}

// JarCount returns how many jars exist.
func JarCount() int { return len(jars) }

// Stats returns (jars, openJars, escrowedUgnot, contributions).
func Stats() (int, int, int64, int) {
	open, contributors := 0, 0
	var escrow int64
	for _, jar := range jars {
		if !jar.Closed {
			open++
		}
		escrow += jar.Raised
		contributors += len(jar.Contribs)
	}
	return len(jars), open, escrow, contributors
}

func percent(jar *Jar) int64 {
	if jar.Target <= 0 {
		return 0
	}
	if jar.Raised >= jar.Target {
		return 100
	}
	// Divide first: Raised*100 overflows int64 for huge escrow values.
	return jar.Raised / (jar.Target/100 + 1)
}

func sortedContribs(jar *Jar) []Contribution {
	out := make([]Contribution, len(jar.Contribs))
	copy(out, jar.Contribs)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].Amount > out[j-1].Amount; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func mustJar(id int) *Jar {
	for _, jar := range jars {
		if jar.ID == id {
			return jar
		}
	}
	panic("goaljar: jar not found")
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
}

func status(jar *Jar) string {
	switch {
	case jar.Closed:
		return "closed (owner withdrew)"
	case jar.Raised >= jar.Target:
		return "target reached, owner can withdraw"
	case time.Now().Unix() > jar.Deadline:
		return "deadline passed, contributors can refund"
	default:
		return "open"
	}
}

func progressBar(raised, target int64) string {
	const width = 20
	filled := 0
	if target > 0 && raised >= target {
		filled = width
	} else if target > 0 {
		filled = int(raised / (target/width + 1))
		if filled > width {
			filled = width
		}
	}
	return "[" + strings.Repeat("#", filled) + strings.Repeat("-", width-filled) + "]"
}

// Render is the gnoweb page: every jar, its progress and contributors.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# GoalJar\n\n")
	b.WriteString("**All-or-nothing group savings, escrowed by this realm.** ")
	b.WriteString("Reach the target and the owner withdraws; miss it by the deadline and everyone refunds their own contribution.\n\n")
	b.WriteString("Use the **Actions** tab: `CreateJar`, `Contribute` (attach ugnot), `Withdraw`, `Refund`. 1 GNOT = 1,000,000 ugnot.\n\n")
	if len(jars) == 0 {
		b.WriteString("No jars yet. Open the first one.\n")
		return b.String()
	}
	for _, jar := range jars {
		b.WriteString("## #" + strconv.Itoa(jar.ID) + " " + jar.Title + "\n\n")
		b.WriteString(progressBar(jar.Raised, jar.Target) + " " + strconv.FormatInt(percent(jar), 10) + "% " +
			strconv.FormatInt(jar.Raised, 10) + " / " + strconv.FormatInt(jar.Target, 10) + " ugnot\n\n")
		b.WriteString("- Status: " + status(jar) + "\n")
		b.WriteString("- Owner: `" + string(jar.Owner) + "`\n")
		b.WriteString("- Deadline (unix): " + strconv.FormatInt(jar.Deadline, 10) + "\n")
		if len(jar.Contribs) > 0 {
			b.WriteString("- Leaderboard:\n")
			for rank, c := range sortedContribs(jar) {
				_ = rank
				b.WriteString("  - `" + string(c.From) + "`: " + strconv.FormatInt(c.Amount, 10) + " ugnot\n")
			}
		}
		b.WriteString("\n")
	}
	return b.String()
}
