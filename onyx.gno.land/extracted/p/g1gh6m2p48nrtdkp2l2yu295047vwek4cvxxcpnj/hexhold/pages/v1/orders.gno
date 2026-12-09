package pages

import (
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

// Orders is a form that builds a turn's orders, seals them and fills in a
// Play call. The node behind gnoweb computes the page and so sees the orders;
// the web client seals them in the browser instead.
//
// p is the player the query names, already checked, or 0; name and army are
// theirs. seal returns the commitment of orders and a salt for turn open.
// The page shows only values it has checked, never raw input.
func Orders(base string, w *engine.World, open, p int, name string, army [engine.NumClasses]int, query string,
	seal func(orders, salt string) string) string {
	q, _ := url.ParseQuery(query)
	var b strings.Builder
	b.WriteString("# Order helper · turn " + strconv.Itoa(open) + "\n\n[Back to the map](" + base + ") · [Hex numbers](" + base + ":map)\n\n")
	b.WriteString("Fill in the orders you want, up to " + strconv.Itoa(engine.MaxOrders) + ", and a secret salt. " +
		"The page seals them into a commitment and fills in your Play call. " +
		"The gnoweb server sees what you type here; other players do not, until you reveal.\n\n")
	who := ""
	if p > 0 {
		who = strconv.Itoa(p)
		b.WriteString("You are " + name + ". See [your hexes and their neighbours](" + base + ":player/" + who + ").\n\n")
	}
	salt, last, lastSalt := checked(q)

	b.WriteString("<gno-form path=\"orders\">\n")
	input := func(name, label, value string) {
		b.WriteString("  <gno-input name=\"" + name + "\" description=\"" + label + "\" value=\"" + value + "\" />\n")
	}
	input("player", "Your player number", who)
	input("salt", "Secret salt: 8 to 64 letters or digits", salt)
	view.OrderFields(&b, q, w, army)
	input("last", "To reveal: last turn's orders (the link this page gave you fills them in)", last)
	input("lastsalt", "To reveal: last turn's salt", lastSalt)
	b.WriteString("</gno-form>\n\n")
	if query == "" {
		return b.String()
	}

	fail := func(problem string) string { return b.String() + "**" + problem + "**\n" }
	if p == 0 {
		return fail("Give your player number. It is on the map page, next to your address.")
	}
	orders, problem := view.ReadOrders(q, w)
	if problem != "" {
		return fail(problem)
	}
	commitment := ""
	if orders != "" || q.Get("salt") != "" {
		if problem := saltProblem(q.Get("salt")); problem != "" {
			return fail(problem)
		}
		commitment = seal(orders, salt)
	}
	if q.Get("last") != "" || q.Get("lastsalt") != "" {
		if _, err := engine.ParseOrders(q.Get("last")); err != nil {
			return fail("Last turn's orders cannot be read. Paste them exactly as this page showed them.")
		}
		if problem := saltProblem(q.Get("lastsalt")); problem != "" {
			return fail("Last turn's salt: " + problem)
		}
	}
	if commitment == "" && last == "" && lastSalt == "" {
		return fail("There is nothing to send yet.")
	}

	b.WriteString("## Your Play call\n\n")
	if commitment != "" {
		b.WriteString("Your orders for turn " + strconv.Itoa(open) + ":\n\n")
		parsed, _ := engine.ParseOrders(orders)
		for k, o := range parsed {
			b.WriteString(strconv.Itoa(k+1) + ". " + view.Order(w, o) + "\n")
		}
		if len(parsed) == 0 {
			b.WriteString("None: you sit this turn out.\n")
		}
		b.WriteString("\nAs text: `" + orders + "`. Commitment: `" + commitment + "`\n\n")
	}
	b.WriteString("Send this before turn " + strconv.Itoa(open) + " closes.\n\n")
	b.WriteString("<gno-form exec=\"Play\">\n")
	field := func(name, value, label string) {
		b.WriteString("  <gno-input name=\"" + name + "\" value=\"" + value + "\" description=\"" + label + "\" readonly=\"true\" />\n")
	}
	field("turn", strconv.Itoa(open), "Turn")
	field("commitment", commitment, "Commitment for this turn")
	field("orders", last, "Last turn's orders, revealed")
	field("salt", lastSalt, "Last turn's salt, revealed")
	b.WriteString("</gno-form>\n\n")
	if commitment != "" {
		reveal := base + ":orders?player=" + who + "&last=" + url.QueryEscape(orders) + "&lastsalt=" + salt
		b.WriteString("**Next epoch, reveal these orders**, or they cost you " + strconv.Itoa(engine.ForfeitPercent) +
			"% of your gold. Save [this link](" + reveal + "): it opens this page with the reveal filled in. " +
			"Keep it private until then.\n")
	}
	return b.String()
}

// checked returns the salt and the reveal from the form, each emptied if it
// does not pass its check.
func checked(q url.Values) (salt, last, lastSalt string) {
	if saltProblem(q.Get("salt")) == "" {
		salt = q.Get("salt")
	}
	if orders, err := engine.ParseOrders(q.Get("last")); err == nil {
		last = engine.FormatOrders(orders)
	}
	if saltProblem(q.Get("lastsalt")) == "" {
		lastSalt = q.Get("lastsalt")
	}
	return salt, last, lastSalt
}

// saltProblem says what is wrong with a salt, or returns "".
func saltProblem(salt string) string {
	if len(salt) < 8 || len(salt) > 64 {
		return "The salt must be 8 to 64 letters or digits."
	}
	for _, c := range salt {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			return "The salt can only have letters and digits."
		}
	}
	return ""
}
