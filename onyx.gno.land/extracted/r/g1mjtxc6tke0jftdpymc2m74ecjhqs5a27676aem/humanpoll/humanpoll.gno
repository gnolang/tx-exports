// Package humanpoll shows Vouchbook in use: a yes/no poll where only trusted
// (vouched-for) people can vote, one vote each. Bots can call it; their votes are refused.
package humanpoll

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook"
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
	return ufmt.Sprintf("# Human poll\n\n**%s**\n\n- Yes: %d\n- No: %d\n\nOnly addresses trusted in [Vouchbook](/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook) can vote, one vote each. Call `Vote(true)` or `Vote(false)`.\n", Question, yes, no)
}
