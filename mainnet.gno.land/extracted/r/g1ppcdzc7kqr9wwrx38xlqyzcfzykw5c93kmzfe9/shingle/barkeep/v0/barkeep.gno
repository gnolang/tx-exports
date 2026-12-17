// Package barkeep is a tiny tavern counter that hangs out its Shingle: it
// builds an agent card in init and renders it at ":agent-card". It has one
// read skill (Menu), one write skill (Order) and a second read skill
// (Orders).
package barkeep

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	selfPath     = "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/barkeep/v0"
	interfaceURL = "https://shingle-tavern.fly.dev"
	keepOrders   = 100
	listOrders   = 20
)

var menu = []string{"ale", "mead", "cider", "stew", "bread"}

// order is one recorded order.
type order struct {
	caller address
	item   string
	height int64
}

var (
	orders   = avl.NewTree() // zero-padded seq -> *order, newest kept
	lastSeq  uint64
	counts   = map[string]int{} // item -> orders ever placed
	dayIndex int64
	dayCount int

	card               *shingle.Card
	cardJSON, cardSign string // built once in init
)

func init() {
	card = shingle.NewCard(
		"Barkeep",
		"A tiny tavern counter: read the menu, place an order. Example of a realm hanging out its Shingle.",
		"0.1.0", selfPath, runtime.ChainID(), interfaceURL,
	)
	card.AddSkill(shingle.Skill{
		ID: "menu", Name: "Menu",
		Description: "List what the tavern serves, comma-separated.",
		Examples:    []string{"What is on the menu?"},
		Kind:        shingle.Read, Function: "Menu",
	})
	card.AddSkill(shingle.Skill{
		ID: "order", Name: "Order",
		Description: "Order one item from the menu. Recorded on chain under your address.",
		Examples:    []string{"Order an ale"},
		Kind:        shingle.Write, Function: "Order",
		Params: []shingle.Param{{Name: "item", Type: "string"}},
	})
	card.AddSkill(shingle.Skill{
		ID: "recent_orders", Name: "Recent orders",
		Description: "The newest 20 orders as JSON: caller, item, height.",
		Kind:        shingle.Read, Function: "Orders",
	})
	cardJSON = card.JSON()
	cardSign = card.Sign("VERIFIED")
}

// Menu returns the menu, comma-separated.
func Menu() string {
	return strings.Join(menu, ", ")
}

// Order records an order for item. item must be on the menu.
func Order(cur realm, item string) {
	if !onMenu(item) {
		panic("barkeep: not on the menu")
	}
	lastSeq++
	orders.Set(seqKey(lastSeq), &order{
		caller: cur.Previous().Address(),
		item:   item,
		height: runtime.ChainHeight(),
	})
	for orders.Size() > keepOrders {
		k, _ := orders.GetByIndex(0)
		orders.Remove(k)
	}
	counts[item]++

	day := time.Now().Unix() / 86400
	if day != dayIndex {
		dayIndex = day
		dayCount = 0
	}
	dayCount++
}

// Orders returns the newest 20 orders as a JSON array, newest first.
func Orders() string {
	var b strings.Builder
	b.WriteString("[")
	n := 0
	orders.ReverseIterate("", "", func(_ string, v any) bool {
		o := v.(*order)
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"caller":`)
		b.WriteString(shingle.Quote(o.caller.String()))
		b.WriteString(`,"item":`)
		b.WriteString(shingle.Quote(o.item))
		b.WriteString(`,"height":`)
		b.WriteString(strconv.FormatInt(o.height, 10))
		b.WriteString("}")
		n++
		return n >= listOrders
	})
	b.WriteString("]")
	return b.String()
}

// Render: "" shows the sign; "agent-card" returns the card JSON. Any
// "?query" is dropped first.
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	if path == "agent-card" {
		return cardJSON
	}
	return cardSign +
		"\nOrders today: " + strconv.Itoa(ordersToday()) + "\n\n" +
		"Most ordered: " + mostOrdered() + "\n\n" +
		"## How to adopt Shingle\n\n" + adoptSnippet
}

// mostOrdered returns the item with the most orders ever, as "ale (3)";
// ties go to the item listed first on the menu.
func mostOrdered() string {
	best, n := "", 0
	for _, m := range menu {
		if counts[m] > n {
			best, n = m, counts[m]
		}
	}
	if n == 0 {
		return "nothing yet"
	}
	return best + " (" + strconv.Itoa(n) + ")"
}

func ordersToday() int {
	if time.Now().Unix()/86400 != dayIndex {
		return 0
	}
	return dayCount
}

func onMenu(item string) bool {
	for _, m := range menu {
		if m == item {
			return true
		}
	}
	return false
}

func seqKey(n uint64) string {
	s := strconv.FormatUint(n, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

const adoptSnippet = "Import the package, build a card in `init`, render `:agent-card`:\n\n" +
	"```go\n" +
	"import \"gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0\"\n" +
	"\n" +
	"var card *shingle.Card\n" +
	"\n" +
	"func init() {\n" +
	"\tcard = shingle.NewCard(\"Barkeep\", \"A tiny tavern counter.\", \"0.1.0\",\n" +
	"\t\t\"gno.land/r/<you>/barkeep\", \"gnoland-1\", \"https://shingle-tavern.fly.dev\")\n" +
	"\tcard.AddSkill(shingle.Skill{ID: \"menu\", Name: \"Menu\", Kind: shingle.Read, Function: \"Menu\",\n" +
	"\t\tDescription: \"List what the tavern serves.\"})\n" +
	"\tcard.AddSkill(shingle.Skill{ID: \"order\", Name: \"Order\", Kind: shingle.Write, Function: \"Order\",\n" +
	"\t\tDescription: \"Order one item from the menu.\",\n" +
	"\t\tParams:      []shingle.Param{{Name: \"item\", Type: \"string\"}}})\n" +
	"}\n" +
	"\n" +
	"func Render(path string) string {\n" +
	"\tif path == \"agent-card\" {\n" +
	"\t\treturn card.JSON()\n" +
	"\t}\n" +
	"\treturn card.Sign(\"VERIFIED\")\n" +
	"}\n" +
	"```\n"
