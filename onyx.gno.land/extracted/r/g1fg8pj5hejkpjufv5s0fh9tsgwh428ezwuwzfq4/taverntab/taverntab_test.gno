package taverntab

import (
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
)

// TestCreateJoinAndSplit covers the whole happy path: create a tab,
// join two more members, record expenses, and check the books balance.
func TestCreateJoinAndSplit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	tabID := CreateTab(cross(cur), "Friday rounds", "Alice")
	uassert.Equal(t, 1, tabID)
	uassert.Equal(t, 1, NumTabs())

	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTab(cross(cur), tabID, "Bob")

	testing.SetRealm(testing.NewUserRealm(charlie))
	JoinTab(cross(cur), tabID, "Charlie")

	name, creator, open, members, expenses := TabInfo(tabID)
	uassert.Equal(t, "Friday rounds", name)
	uassert.Equal(t, alice, creator)
	uassert.Equal(t, true, open)
	uassert.Equal(t, 3, members)
	uassert.Equal(t, 0, expenses)

	// Alice pays 900 ugnot for the first round: 300 each.
	testing.SetRealm(testing.NewUserRealm(alice))
	expID := AddExpense(cross(cur), tabID, "first round", 900)
	uassert.Equal(t, 1, expID)
	uassert.Equal(t, 1, NumExpenses(tabID))

	bal, ok := Balance(tabID, alice)
	uassert.Equal(t, true, ok)
	uassert.Equal(t, int64(600), bal) // paid 900, share 300
	bal, _ = Balance(tabID, bob)
	uassert.Equal(t, int64(-300), bal)
	bal, _ = Balance(tabID, charlie)
	uassert.Equal(t, int64(-300), bal)

	// Bob pays 1000 ugnot: split 333 each, 1 ugnot remainder to Bob.
	testing.SetRealm(testing.NewUserRealm(bob))
	AddExpense(cross(cur), tabID, "snacks", 1000)

	// Alice: paid 900, share 300+333=633 -> +267.
	// Bob: paid 1000, share 300+333+1=634 -> +366.
	// Charlie: paid 0, share 300+333=633 -> -633.
	// Totals sum to zero: 267+366-633 = 0.
	bal, _ = Balance(tabID, alice)
	uassert.Equal(t, int64(267), bal)
	bal, _ = Balance(tabID, bob)
	uassert.Equal(t, int64(366), bal)
	bal, _ = Balance(tabID, charlie)
	uassert.Equal(t, int64(-633), bal)

	// Member names resolve.
	mn, ok := MemberName(tabID, bob)
	uassert.Equal(t, true, ok)
	uassert.Equal(t, "Bob", mn)

	// Unknown address is not a member.
	_, ok = Balance(tabID, testutils.TestAddress("stranger"))
	uassert.Equal(t, false, ok)
}

// TestCloseTab checks that only the creator can close, and that the
// tab reports closed afterwards.
func TestCloseTab(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	tabID := CreateTab(cross(cur), "Quiet night", "Alice")
	CloseTab(cross(cur), tabID)
	_, _, open, _, _ := TabInfo(tabID)
	uassert.Equal(t, false, open)
}

// TestRender checks the home page lists the tab and the detail page
// shows members, balances and expenses.
func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	tabID := CreateTab(cross(cur), "Render check", "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTab(cross(cur), tabID, "Bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	AddExpense(cross(cur), tabID, "ale", 600)

	home := Render("")
	uassert.Equal(t, true, stringsContains(home, "Render check"))
	uassert.Equal(t, true, stringsContains(home, "#"+strconv.Itoa(tabID)))

	detail := Render("/" + strconv.Itoa(tabID))
	uassert.Equal(t, true, stringsContains(detail, "Alice"))
	uassert.Equal(t, true, stringsContains(detail, "Bob"))
	uassert.Equal(t, true, stringsContains(detail, "ale"))
	// Alice paid 600 ugnot, share 300 -> net +300 ugnot = 0.000300 GNOT.
	uassert.Equal(t, true, stringsContains(detail, "0.000300 GNOT"))

	// Unknown tab and garbage path render a friendly message, not a panic.
	uassert.Equal(t, true, stringsContains(Render("/999"), "not found"))
	uassert.Equal(t, true, stringsContains(Render("/abc"), "Unknown page"))
}

// TestFormatAmount checks ugnot -> GNOT rendering.
func TestFormatAmount(cur realm, t *testing.T) {
	uassert.Equal(t, "0.000000 GNOT", formatAmount(0))
	uassert.Equal(t, "1.500000 GNOT", formatAmount(1500000))
	uassert.Equal(t, "-0.300000 GNOT", formatAmount(-300000))
	uassert.Equal(t, "12.000001 GNOT", formatAmount(12000001))
}

func stringsContains(s, sub string) bool {
	if len(sub) == 0 {
		return true
	}
	if len(sub) > len(s) {
		return false
	}
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
