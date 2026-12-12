package tavernledger

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	maxName     = 32
	maxMessage  = 240
	recentLimit = 10
)

type Guest struct {
	Address address
	Name    string
	Message string
	Tip     int64
	At      int64
}

var (
	guests    []Guest
	totalTips int64
	topPatron address
	topTip    int64
	visits    int
	openedAt  int64
)

func init() {
	openedAt = time.Now().Unix()
}

// Enter signs the guestbook without sending a tip.
func Enter(cur realm, name, message string) {
	assertUserCall(cur)
	name, message = clean(name, message)
	addr := cur.Previous().Address()
	addGuest(addr, name, message, 0)
	chain.Emit("GuestEntered", "guest", addr.String(), "name", name)
}

// Tip signs the guestbook and sends GNOT to the tavern.
func Tip(cur realm, name, message string) {
	assertUserCall(cur)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("tip must send ugnot")
	}

	name, message = clean(name, message)
	addr := cur.Previous().Address()
	addGuest(addr, name, message, sent)
	totalTips += sent

	if sent > topTip {
		topTip = sent
		topPatron = addr
	}

	chain.Emit("TipReceived", "guest", addr.String(), "name", name, "ugnot", strconv.FormatInt(sent, 10))
}

func addGuest(addr address, name, message string, tip int64) {
	guests = append(guests, Guest{
		Address: addr,
		Name:    name,
		Message: message,
		Tip:     tip,
		At:      time.Now().Unix(),
	})
	visits++
}

func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted")
	}
}

func clean(name, message string) (string, string) {
	name = strings.TrimSpace(name)
	message = strings.TrimSpace(message)

	if len(name) > maxName {
		panic("name too long")
	}
	if len(message) > maxMessage {
		panic("message too long")
	}
	if message == "" {
		panic("message required")
	}
	if name == "" {
		name = "anonymous"
	}

	return name, message
}

func formatGnot(ugnot int64) string {
	return strconv.FormatFloat(float64(ugnot)/1e6, 'f', 6, 64) + " GNOT"
}

func Render(path string) string {
	var b strings.Builder

	b.WriteString("# Tavern Ledger\n\n")
	b.WriteString("A public guestbook and tip jar on Gno.land. Sign the ledger, leave a message, and optionally tip the tavern in GNOT.\n\n")
	b.WriteString("**Visits:** ")
	b.WriteString(strconv.Itoa(visits))
	b.WriteString("  \n")
	b.WriteString("**Total tips:** ")
	b.WriteString(formatGnot(totalTips))
	b.WriteString("  \n")
	b.WriteString("**Opened at:** ")
	b.WriteString(strconv.FormatInt(openedAt, 10))
	b.WriteString(" (unix)\n\n")

	if topTip > 0 {
		b.WriteString("## Top patron\n\n")
		b.WriteString("- ")
		b.WriteString(topPatron.String())
		b.WriteString(" tipped ")
		b.WriteString(formatGnot(topTip))
		b.WriteString("\n\n")
	}

	if len(guests) == 0 {
		b.WriteString("_No guests yet. Be the first to sign the ledger._\n")
		return b.String()
	}

	b.WriteString("## Recent guests\n\n")
	start := len(guests) - recentLimit
	if start < 0 {
		start = 0
	}

	for i := len(guests) - 1; i >= start; i-- {
		g := guests[i]
		b.WriteString("- **")
		b.WriteString(g.Name)
		b.WriteString("** (")
		b.WriteString(g.Address.String())
		b.WriteString("): ")
		b.WriteString(g.Message)
		if g.Tip > 0 {
			b.WriteString(" — tip ")
			b.WriteString(formatGnot(g.Tip))
		}
		b.WriteString("\n")
	}

	return b.String()
}

// GuestCount returns the total number of signed entries.
func GuestCount() int {
	return len(guests)
}

// TotalTips returns the total tips in ugnot.
func TotalTips() int64 {
	return totalTips
}

// TopPatron returns the address of the largest tipper.
func TopPatron() string {
	return topPatron.String()
}

// Visits returns the number of guestbook entries.
func Visits() int {
	return visits
}
