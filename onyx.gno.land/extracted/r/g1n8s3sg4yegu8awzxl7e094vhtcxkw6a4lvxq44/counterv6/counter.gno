// Package counter is a second, independent realm that calls Bar Tab's public Check before it takes an agent's order: a
// shop counter that will not start work for an agent whose tab would not pay. It holds no funds and moves no coins; it
// only asks gno.land/r/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/bartab and writes down what it was told. The agent then pays with bartab.Order as usual,
// and the tab's owner keeps every limit (caps, holds, payee list, the Freeze pause switch).
package counterv6

import (
	"strconv"
	"strings"

	bartab "gno.land/r/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/bartabv6"
)

const maxLog = 50

// Ask is one question the counter put to Bar Tab.
type Ask struct {
	Tab    int
	Agent  address
	Item   string
	Price  int64
	Kind   string
	Reason string
}

var (
	shopOwner address // who set the menu; payments go to this address
	menu      = map[string]int64{}
	items     []string
	asks      []Ask
)

// Open sets up the counter: the caller becomes the shop, and payments for its items go to the caller's address.
func Open(cur realm) {
	if shopOwner != address("") {
		panic("counter already open")
	}
	shopOwner = cur.Previous().Address()
}

// SetItem puts an item on the menu at a price in the tab's smallest unit (ugnot for a GNOT tab).
func SetItem(cur realm, name string, price int64) {
	if cur.Previous().Address() != shopOwner {
		panic("only the shop can set the menu")
	}
	if name == "" || len(name) > 32 || price <= 0 {
		panic("bad item")
	}
	if _, ok := menu[name]; !ok {
		if len(items) >= 20 {
			panic("menu full")
		}
		items = append(items, name)
	}
	menu[name] = price
}

// Request is what an agent calls before ordering: the counter asks Bar Tab whether the agent's tab would pay the shop for
// the item right now, logs the answer and returns it ("allow", "hold:<reason>" or "deny:<reason>"). On "allow" the agent
// can pay with bartab.Order(tab, shop, price); on anything else the counter does not start the work.
func Request(cur realm, tabID int, item string) string {
	price, ok := menu[item]
	if !ok {
		panic("not on the menu")
	}
	agent := cur.Previous().Address()
	kind, reason := bartab.Check(tabID, agent, shopOwner, price)
	if len(asks) >= maxLog {
		asks = asks[1:]
	}
	asks = append(asks, Ask{Tab: tabID, Agent: agent, Item: item, Price: price, Kind: kind, Reason: reason})
	if reason == "" {
		return kind
	}
	return kind + ":" + reason
}

// Shop returns the address that items are paid to.
func Shop() address { return shopOwner }

// Render shows the menu and the latest answers Bar Tab gave the counter.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Counter\n\nA shop realm that asks Bar Tab's `Check()` before it takes an agent's order.\n\n")
	b.WriteString("Shop: `" + shopOwner.String() + "`\n\n## Menu\n\n")
	for _, n := range items {
		b.WriteString("- " + n + ": " + strconv.FormatInt(menu[n], 10) + "\n")
	}
	b.WriteString("\n## Latest answers from Bar Tab\n\n| tab | agent | item | price | answer |\n|---|---|---|---|---|\n")
	for i := len(asks) - 1; i >= 0; i-- {
		a := asks[i]
		ans := a.Kind
		if a.Reason != "" {
			ans += ":" + a.Reason
		}
		b.WriteString("| " + strconv.Itoa(a.Tab) + " | `" + short(a.Agent) + "` | " + a.Item + " | " +
			strconv.FormatInt(a.Price, 10) + " | " + ans + " |\n")
	}
	return b.String()
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
