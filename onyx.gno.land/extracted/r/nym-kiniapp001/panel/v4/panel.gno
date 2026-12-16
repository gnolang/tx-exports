// Package panel turns the reports of several people into one fact: the median,
// once enough of them have reported. One wrong or dishonest reporter cannot move
// it far. The idea comes from the Median contract of MakerDAO.
//
// Whoever creates a panel chooses its members, so look at who they are.
package panel

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-kiniapp001/claim/v4"
	"gno.land/r/nym-kiniapp001/kini/v4"
)

const (
	minMembers = 3
	maxMembers = 15
	maxHours   = 30 * 24
	maxName    = 120
	maxDigits  = 40
	pageSize   = 20
)

type report struct {
	member address
	value  string
	at     time.Time
}

type panel struct {
	id, quorum, hours int
	name              string
	members           []address
	reports           []report // the last one of each member
}

var panels = bptree.NewBPTree32() // id -> *panel

// Create starts a panel. members is a list of addresses separated by commas.
// quorum is how many reports, each at most hours old, are needed; it must be
// more than half of the members.
func Create(cur realm, name, members string, quorum, hours int) int {
	if !oneLine(name) {
		panic("the name must be one line of 1 to " + itoa(maxName) + " bytes")
	}
	p := &panel{id: panels.Size() + 1, name: name, quorum: quorum, hours: hours}
	for _, s := range strings.Split(members, ",") {
		member := address(strings.TrimSpace(s))
		if !member.IsValid() {
			panic("not an address: " + s)
		}
		if p.has(member) {
			panic("a member is listed twice: " + s)
		}
		p.members = append(p.members, member)
	}
	if len(p.members) < minMembers || len(p.members) > maxMembers {
		panic("a panel has " + itoa(minMembers) + " to " + itoa(maxMembers) + " members")
	}
	if quorum <= len(p.members)/2 || quorum > len(p.members) {
		panic("the quorum must be more than half of the members")
	}
	if hours < 1 || hours > maxHours {
		panic("reports can stay good for 1 to " + itoa(maxHours) + " hours")
	}
	panels.Set(key(p.id), p)
	chain.Emit("PanelCreated", "panel", itoa(p.id))
	return p.id
}

// Report stores the value that the calling member sees, and records the median
// as a Kini fact if the quorum is there. It returns the median, or "".
func Report(cur realm, id int, value string) string {
	p, ok := panels.Get(key(id)).(*panel)
	if !ok {
		panic("no such panel")
	}
	member := cur.Previous().Address()
	if !p.has(member) {
		panic("only a member can report")
	}
	if len(value) > maxDigits || !claim.IsNumber(value) {
		panic("the value must be a plain number")
	}
	fresh := []report{{member, value, time.Now()}}
	for _, r := range p.reports {
		if r.member != member && time.Since(r.at) <= time.Duration(p.hours)*time.Hour {
			fresh = append(fresh, r)
		}
	}
	p.reports = fresh
	if len(fresh) < p.quorum {
		return ""
	}
	sorted := inOrder(fresh)
	out := sorted[(len(sorted)-1)/2]
	if !kini.RecordWithNote(cross(cur), "p-"+itoa(id), out, "median of "+itoa(len(fresh))+" reports from "+sorted[0]+" to "+sorted[len(sorted)-1]) {
		panic("Kini refused the value")
	}
	return out
}

// inOrder returns the reported values, lowest first. The median is the middle one,
// or the lower of the middle two, so it is always a value somebody reported.
func inOrder(reports []report) []string {
	var sorted []string
	for _, r := range reports {
		i := 0
		for i < len(sorted) {
			if cmp, _ := claim.Compare(sorted[i], r.value); cmp > 0 {
				break
			}
			i++
		}
		sorted = append(sorted[:i], append([]string{r.value}, sorted[i:]...)...)
	}
	return sorted
}

func (p *panel) has(a address) bool {
	for _, m := range p.members {
		if m == a {
			return true
		}
	}
	return false
}

// Render lists the panels, newest first.
func Render(_ string) string {
	self := "/r/nym-kiniapp001/panel/v4"
	out := "# Panel\n\nSeveral people report a number. Once enough of them have, the median becomes a fact that [Kini](/r/nym-kiniapp001/kini/v4) articles can use. Whoever creates a panel chooses its members, so look at who they are.\n\n" +
		"<gno-button href=\"" + self + "$help&func=Create\" label=\"Create a panel\" />\n\n"
	if panels.Size() == 0 {
		return out + "There is no panel yet.\n"
	}
	// ponytail: newest 20 only; page this when there are more.
	panels.ReverseIterateByOffset(0, pageSize, func(_ string, v any) bool {
		p := v.(*panel)
		fact := "gno.land" + self + ":p-" + itoa(p.id)
		value, _, ok := kini.Fact(fact)
		if !ok {
			value = "no median yet"
		}
		out += "### " + itoa(p.id) + ". " + sanitize.InlineText(p.name) + "\n\n**" + value + "**, needs " + itoa(p.quorum) + " of " + itoa(len(p.members)) +
			" members within " + itoa(p.hours) + " hours\n\n- Fact: `" + fact + "`\n"
		for _, m := range p.members {
			out += "- " + m.String()
			for _, r := range p.reports {
				if r.member == m {
					out += " reported " + r.value + " at " + r.at.UTC().Format(time.RFC3339)
				}
			}
			out += "\n"
		}
		out += "\n"
		return false
	})
	return out
}

func oneLine(s string) bool {
	if len(s) > maxName || strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func key(id int) string { return seqid.ID(id).String() }

func itoa(n int) string { return strconv.Itoa(n) }
