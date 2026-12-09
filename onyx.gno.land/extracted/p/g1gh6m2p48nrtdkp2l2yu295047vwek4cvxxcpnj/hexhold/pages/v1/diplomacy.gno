package pages

import (
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

// Treaty binds players A < B in turns From..Until; Until is 0 until one side
// gives notice.
type Treaty struct {
	A, B  int
	From  int
	Until int
}

// Offer is a treaty proposed by one player and not yet answered.
type Offer struct {
	From, To int
}

// Breach is a broken treaty. By is who held the breaker's seat then: if the
// seat changes hands, the mark stays with them.
type Breach struct {
	Player, Victim, Turn int
	By                   address
}

func (tr Treaty) line(names view.Names) string {
	line := names(tr.A) + " and " + names(tr.B) + ", binding from turn " + strconv.Itoa(tr.From)
	if tr.Until > 0 {
		line += ", ending after turn " + strconv.Itoa(tr.Until)
	}
	return line
}

// Breaches lists the treaties broken in turn t, or by player p; 0 means any.
func Breaches(base string, t, p int, breaches []Breach, names view.Names) string {
	out := ""
	for _, br := range breaches {
		if (t == 0 || br.Turn == t) && (p == 0 || br.Player == p) {
			out += "- " + names(br.Player) + " broke the treaty with " + names(br.Victim) +
				" in [turn " + strconv.Itoa(br.Turn) + "](" + base + ":turn/" + strconv.Itoa(br.Turn) + ").\n"
		}
	}
	return out
}

// Diplomacy is the treaty section of the map page.
func Diplomacy(base string, notice int, treaties []Treaty, offers []Offer, breaches []Breach, names view.Names) string {
	var b strings.Builder
	b.WriteString("## Diplomacy\n\n")
	b.WriteString("Two players who [propose](" + base + "$help&func=Propose) a treaty to each other may not march onto each other's land. " +
		"Breaking a treaty is not stopped, but it ends the treaty and marks the breaker for the rest of the season. " +
		"Either side can [cancel](" + base + "$help&func=Cancel) with " + strconv.Itoa(notice) + " epochs' notice. " +
		"House bots answer offers in the crank.\n\n")
	if len(treaties) == 0 && len(offers) == 0 && len(breaches) == 0 {
		return b.String() + "No treaties yet.\n\n"
	}
	for _, tr := range treaties {
		b.WriteString("- 🤝 " + tr.line(names) + "\n")
	}
	for _, o := range offers {
		b.WriteString("- " + names(o.From) + " offers " + names(o.To) + " a treaty\n")
	}
	b.WriteString(Breaches(base, 0, 0, breaches, names) + "\n")
	return b.String()
}

// Relations is player p's diplomacy, for their page.
func Relations(base string, p int, treaties []Treaty, breaches []Breach, names view.Names) string {
	var b strings.Builder
	n := strconv.Itoa(p)
	b.WriteString("[Propose a treaty](" + base + "$help&func=Propose&to=" + n + ") to this player · " +
		"[cancel one](" + base + "$help&func=Cancel&other=" + n + ")\n\n")
	for _, tr := range treaties {
		if tr.A == p || tr.B == p {
			b.WriteString("- 🤝 " + tr.line(names) + "\n")
		}
	}
	b.WriteString(Breaches(base, 0, p, breaches, names) + "\n")
	return b.String()
}
