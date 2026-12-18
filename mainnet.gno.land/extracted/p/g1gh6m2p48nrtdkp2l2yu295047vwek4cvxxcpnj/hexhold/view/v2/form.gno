package view

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
)

// MarchRows is the number of march rows in the order form.
const MarchRows = 3

var (
	classNames    = [engine.NumClasses]string{"spearmen", "riders", "archers"}
	buildingNames = [...]string{"farm", "tower", "barracks"}
	buildingIDs   = [...]int{engine.Farm, engine.Tower, engine.Barracks}
)

// OrderFields writes the fields of an order form, for use inside a
// <gno-form>: one recruit row, one build row, MarchRows march rows and a text
// field for more orders. Values in q that pass the checks are kept; nothing
// else from q is written, so the form never echoes raw input.
func OrderFields(b *strings.Builder, q url.Values, w *engine.World, loadout [engine.NumClasses]int) {
	number := func(name, label string) {
		value := ""
		if n := num(q, name); n >= 0 {
			value = strconv.Itoa(n)
		}
		b.WriteString("  <gno-input name=\"" + name + "\" type=\"number\" description=\"" + label + "\" value=\"" + value + "\" />\n")
	}
	// gnoweb shows a select's options by their values and labels it by its
	// name, so both are words.
	choice := func(name string, values []string) {
		for _, v := range values {
			selected := ""
			if q.Get(name) == v {
				selected = " selected=\"true\""
			}
			b.WriteString("  <gno-select name=\"" + name + "\" value=\"" + v + "\"" + selected + " />\n")
		}
	}
	var prices []string
	for c := 0; c < engine.NumClasses; c++ {
		u, _ := w.Rules().Unit(loadout[c])
		prices = append(prices, classNames[c]+" "+strconv.Itoa(u.Cost))
	}
	var costs []string
	for k, id := range buildingIDs {
		bt, _ := w.Rules().Building(id)
		costs = append(costs, buildingNames[k]+" "+strconv.Itoa(bt.Cost))
	}

	number("rhex", "Recruit at hex (your keep or a barracks)")
	number("rcount", "How many to recruit (gold each: "+strings.Join(prices, ", ")+")")
	choice("recruit_unit", classNames[:])

	number("bhex", "Build at hex (gold: "+strings.Join(costs, ", ")+")")
	choice("building", buildingNames[:])

	for i := 1; i <= MarchRows; i++ {
		k := "m" + strconv.Itoa(i)
		n := strconv.Itoa(i)
		number(k+"from", "March "+n+": from hex")
		number(k+"to", "March "+n+": to the neighbouring hex")
		number(k+"count", "March "+n+": how many")
		choice("march_"+n+"_unit", classNames[:])
	}

	more := ""
	if orders, err := engine.ParseOrders(q.Get("orders")); err == nil {
		more = engine.FormatOrders(orders)
	}
	b.WriteString("  <gno-input name=\"orders\" description=\"More orders as text, such as M:12:13:5:0:0 (optional)\" value=\"" + more + "\" />\n")
}

// ReadOrders reads the fields that OrderFields wrote. It returns the orders in
// their text form, or what is wrong with them.
func ReadOrders(q url.Values, w *engine.World) (string, string) {
	var orders []engine.Order
	if filled(q, "rhex", "rcount") {
		hex, n := num(q, "rhex"), num(q, "rcount")
		if hex < 0 || n < 1 {
			return "", "Recruit: give a hex and how many."
		}
		orders = append(orders, engine.Order{Kind: engine.OrderRecruit, Tile: hex, Class: class(q, "recruit_unit"), Count: n})
	}
	if filled(q, "bhex") {
		hex := num(q, "bhex")
		if hex < 0 {
			return "", "Build: give a hex."
		}
		kind := buildingIDs[0]
		for k, name := range buildingNames {
			if q.Get("building") == name {
				kind = buildingIDs[k]
			}
		}
		orders = append(orders, engine.Order{Kind: engine.OrderBuild, Tile: hex, Building: kind})
	}
	for i := 1; i <= MarchRows; i++ {
		k := "m" + strconv.Itoa(i)
		if !filled(q, k+"from", k+"to", k+"count") {
			continue
		}
		from, to, n := num(q, k+"from"), num(q, k+"to"), num(q, k+"count")
		if from < 0 || to < 0 || n < 1 {
			return "", "March " + strconv.Itoa(i) + ": give the hex to leave, the hex to go to, and how many."
		}
		var u engine.Units
		u[class(q, "march_"+strconv.Itoa(i)+"_unit")] = n
		orders = append(orders, engine.Order{Kind: engine.OrderMarch, Tile: from, To: to, Units: u})
	}
	if text := q.Get("orders"); text != "" {
		more, err := engine.ParseOrders(text)
		if err != nil {
			return "", "The orders typed as text cannot be read. Write them as the rules show, separated by \";\"."
		}
		orders = append(orders, more...)
	}
	if len(orders) > engine.MaxOrders {
		return "", "That is " + strconv.Itoa(len(orders)) + " orders; a turn takes at most " + strconv.Itoa(engine.MaxOrders) + "."
	}
	for _, o := range orders {
		for _, hex := range []int{o.Tile, o.To} {
			if hex >= w.NumTiles() {
				return "", "Hex " + strconv.Itoa(hex) + " is not on the map; hexes go from 0 to " + strconv.Itoa(w.NumTiles()-1) + "."
			}
		}
	}
	return engine.FormatOrders(orders), ""
}

// num reads a whole number from 0 to MaxStack, or returns -1.
func num(q url.Values, key string) int {
	n, err := strconv.Atoi(q.Get(key))
	if err != nil || n < 0 || n > engine.MaxStack {
		return -1
	}
	return n
}

// class reads a unit class, spearmen if none.
func class(q url.Values, key string) int {
	for c, name := range classNames {
		if q.Get(key) == name {
			return c
		}
	}
	return engine.Spear
}

func filled(q url.Values, keys ...string) bool {
	for _, k := range keys {
		if q.Get(k) != "" {
			return true
		}
	}
	return false
}
