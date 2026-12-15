// Package humanpoll shows Vouchbook in use: a yes/no poll where only trusted
// (vouched-for) people can vote, one vote each. Bots can call it; their votes are refused.
package humanpoll

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v3"
)

var (
	Question = "Should Gno.land apps check for real humans before airdrops?"
	votes    = avl.NewTree() // addr -> bool
	yes, no  int
)

func Vote(cur realm, agree bool) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only people can vote")
	}
	who := prev.Address()
	if !vouchbook.IsTrusted(who) {
		panic("not trusted yet: ask 2 trusted people to vouch for you in vouchbook")
	}
	if votes.Has(who.String()) {
		panic("already voted")
	}
	votes.Set(who.String(), agree)
	if agree {
		yes++
	} else {
		no++
	}
}


func Render(_ string) string {
	vouchbookPath := "/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/" + vouchbook.Version
	total := yes + no
	out := "# <gno-icon name=\"chart-bar\" /> Human poll\n\n## " + Question + "\n\n"
	out += "One human, one vote. Bots can call this realm all day; their votes bounce. Only addresses trusted in [Vouchbook](" + vouchbookPath + ") count.\n\n"
	out += "<gno-columns>\n<gno-frame>\n\n" + ufmt.Sprintf("### Yes: %d\n\n%s\n\n", yes, bar(yes, total))
	out += "</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n" + ufmt.Sprintf("### No: %d\n\n%s\n\n", no, bar(no, total))
	out += "</gno-frame>\n</gno-columns>\n\n"
	out += ufmt.Sprintf("**%d** verified human vote(s) so far.\n\n", total)
	out += "## <gno-icon name=\"check-circle\" /> Cast your vote\n\n"
	out += "<gno-form exec=\"Vote\">\n  <gno-input name=\"agree\" type=\"radio\" value=\"true\" placeholder=\"Yes\" />\n  <gno-input name=\"agree\" type=\"radio\" value=\"false\" placeholder=\"No\" />\n</gno-form>\n\n"
	out += "> [!INFO] Not trusted yet?\n> Ask 2 trusted people to vouch for you in [Vouchbook](" + vouchbookPath + "). It takes one transaction each.\n\n"
	out += "<gno-button href=\"" + vouchbookPath + "\" label=\"Open Vouchbook\" variant=\"outline\" />\n"
	return out
}

// bar draws a 20-cell text bar with the share of votes.
func bar(n, total int) string {
	pct := 0
	if total > 0 {
		pct = n * 100 / total
	}
	full := pct / 5
	return "`" + strings.Repeat("█", full) + strings.Repeat("░", 20-full) + "` " + ufmt.Sprintf("%d%%", pct)
}
