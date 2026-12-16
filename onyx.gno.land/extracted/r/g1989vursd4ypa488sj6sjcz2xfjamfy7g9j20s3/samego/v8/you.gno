package samego

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Every transaction that reaches this realm is counted under the address that
// called it, so anyone can open the page of what their own address did here.

type person struct {
	visits, writes, rechecks, quizzes int
	first, last                       int64 // blocks of the first and latest transaction
}

var (
	people  avl.Tree // address -> *person
	totalTx int      // transactions recorded here (a panicking one records nothing)
)

func record(addr, kind string) {
	p := &person{first: runtime.ChainHeight()}
	if people.Has(addr) {
		p = people.Get(addr).(*person)
	}
	switch kind {
	case "visit":
		p.visits++
	case "write":
		p.writes++
	case "recheck":
		p.rechecks++
	case "quiz":
		p.quizzes++
	}
	p.last = runtime.ChainHeight()
	people.Set(addr, p)
	totalTx++
}

// queryAddr reads the address from "you?addr=<address>", the path gnoweb's
// form sends.
func queryAddr(path string) string {
	_, q, _ := strings.Cut(path, "?")
	for _, kv := range strings.Split(q, "&") {
		if v, ok := strings.CutPrefix(kv, "addr="); ok {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

func youForm() string {
	return "<gno-form path=\"you\">\n  <gno-input name=\"addr\" placeholder=\"your g1... address\" description=\"See what your address did here\" />\n</gno-form>\n"
}

func renderActivity() string {
	name := realmName()
	var b strings.Builder
	b.WriteString("## Who has used it\n\n")
	if totalTx == 0 {
		b.WriteString("Nobody has sent a transaction here yet.\n\n")
	} else {
		b.WriteString(plural(people.Size(), "address has", "addresses have") + " sent " + plural(totalTx, "transaction", "transactions") + " here: Visit, Write, Recheck and the eight-question check. A failed transaction, like PanicAfterWrite's, leaves no trace.\n\n")
	}
	b.WriteString(youForm() + "\n")
	b.WriteString("Or open `/r/" + name + ":you/<address>`.\n\n")
	return b.String()
}

func renderYou(addr string) string {
	name := realmName()
	if !address(addr).IsValid() {
		return "# Not an address\n\n`" + plain(addr) + "` isn't a Gno address.\n\n" + youForm()
	}
	if !people.Has(addr) {
		return "# Nothing yet\n\n`" + addr + "` hasn't sent a transaction here yet. Start with [Visit](/r/" + name + "$help&func=Visit), [Recheck](/r/" + name + "$help&func=Recheck) or [the eight-question check](/r/" + name + ":quiz).\n"
	}
	p := people.Get(addr).(*person)
	var b strings.Builder
	b.WriteString("# What `" + short(addr) + "` did here\n\n")
	b.WriteString("`" + addr + "`, first at block " + strconv.FormatInt(p.first, 10) + ", latest at block " + strconv.FormatInt(p.last, 10) + ".\n\n")
	b.WriteString("| Transaction | Count |\n|---|---|\n")
	b.WriteString("| Visit | " + strconv.Itoa(p.visits) + " |\n")
	b.WriteString("| Write | " + strconv.Itoa(p.writes) + " |\n")
	b.WriteString("| Recheck | " + strconv.Itoa(p.rechecks) + " |\n")
	quiz := "not taken"
	if scores.Has(addr) {
		s := scores.Get(addr).(*score)
		quiz = plural(s.tries, "try", "tries") + ", best " + strconv.Itoa(s.right) + " of " + strconv.Itoa(len(quizIDs))
	}
	b.WriteString("| Eight-question check | " + quiz + " |\n\n")
	if scores.Has(addr) {
		b.WriteString("[Your answers, checked against Gno now](/r/" + name + ":quiz/" + addr + ") · ")
	}
	b.WriteString("[Every experiment](/r/" + name + ")\n")
	return b.String()
}
