package kitty

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// TestDemoScript replays scripts/demo.sh call by call and checks the values
// the README's "Reading the books" table shows, so that table is real output
// and not made up.
func TestDemoScript(cur realm, t *testing.T) {
	k0, e0, s0, g0 := GlobalStats()

	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "Friday night out", "ada", string(bo)+":bo,"+string(cy)+":cy,"+string(di)+":di")
	AddExpense(cross(cur), id, "84", "me", "all", "#food dinner at Mama's")
	testing.SetRealm(testing.NewUserRealm(bo))
	AddExpense(cross(cur), id, "36.5", "me", "ada,bo,cy", "#drinks (di was driving)")
	testing.SetRealm(testing.NewUserRealm(cy))
	AddExpense(cross(cur), id, "20", "me", "cy:5,di:15", "#transport taxi home")
	testing.SetRealm(testing.NewUserRealm(di))
	oops := AddExpense(cross(cur), id, "10", "me", "all", "oops")
	Void(cross(cur), id, oops, "typo")
	sent := chain.Coins{{"ugnot", 40_000_000}}
	testing.IssueCoins(realmAddr, sent)
	testing.SetOriginSend(sent)
	Settle(cross(cur), id, "ada")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bo))
	RecordPayment(cross(cur), id, "cy", "3.333333", "cash at the bar")

	sid := strconv.Itoa(id)
	uassert.Equal(t, string(ada)+":14833333,"+string(bo)+":0,"+string(cy)+":-14833333,"+string(di)+":0", Balances(id))
	uassert.Equal(t, string(cy)+">"+string(ada)+":14833333", Transfers(id))
	uassert.Equal(t, "ok", Audit(id))
	name, creator, closed, members, events := Info(id)
	uassert.Equal(t, "Friday night out", name)
	uassert.Equal(t, ada, creator)
	uassert.False(t, closed)
	uassert.Equal(t, 4, members)
	uassert.Equal(t, 7, events)
	uassert.Equal(t, int64(-14833333), BalanceOf(id, cy))
	to, amt := NextPayment(id, cy)
	uassert.Equal(t, ada, to)
	uassert.Equal(t, int64(14833333), amt)
	uassert.Equal(t, "id="+sid+` status=open members=4 events=7 spent=140500000 unit=GNOT open=2 payments=1 name="Friday night out"`, Summary(id))
	uassert.True(t, strings.HasPrefix(DebtsOf(cy), sid+">"+string(ada)+":14833333"), DebtsOf(cy))
	uassert.Equal(t,
		"6 3 1234567890 "+string(di)+" "+string(di)+" "+string(ada)+` 36000000 0 - - ""`+"\n"+
			"7 4 1234567890 "+string(bo)+" "+string(cy)+" "+string(bo)+` 3333333 0 - - "cash at the bar"`,
		EventsSince(id, 5, 2))
	k1, e1, s1, g1 := GlobalStats()
	uassert.Equal(t, k0+1, k1)
	uassert.Equal(t, e0+3, e1)
	uassert.Equal(t, s0+140_500_000, s1)
	uassert.Equal(t, g0+36_000_000, g1)

	// The receipt the demo video shows (event 6), and di's refund.
	e := getKitty(id).event(6)
	uassert.Equal(t, int64(4_000_000), e.Refund)
	has(t, Render(sid+"/receipt/6"), "| **Amount** | **36 GNOT** |")
}
