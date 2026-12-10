package netting

// Regression tests for the four findings of the portfolio audit of
// 2026-12-04 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md) that v2 fixes.
// Each was first written by an independent reviewer as a test that FAILED
// on v1's bytes; here each asserts the fixed behaviour.

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const auditMaxInt64 = int64(9223372036854775807)

// W3D-1 (RED in v1). One account, no coins: open a set, admit itself and a
// stranger, declare MaxInt64 minus the running total, close. In v1 every
// later Close then panicked "lifetime gross value would overflow". In v2
// the counter saturates and an honest Close still works.
func TestAudit202612_W3D1_CoinlessDeclarationCannotStopLaterCloses(cur realm, t *testing.T) {
	begin()
	savedGross, savedNet := lifetimeGrossValue, lifetimeNetValue

	honestConv := testutils.TestAddress("a12honestconv")
	hb := testutils.TestAddress("a12honestb")
	hc := testutils.TestAddress("a12honestc")
	attacker := testutils.TestAddress("a12attacker")
	stranger := testutils.TestAddress("a12stranger")

	hid := openAs(cur, honestConv, "honest circle")
	admitAs(cur, honestConv, hid, hb)
	admitAs(cur, honestConv, hid, hc)
	declareAs(cur, hb, hid, hc, 5_000)
	declareAs(cur, hc, hid, hb, 5_000)

	aid := openAs(cur, attacker, "grief")
	admitAs(cur, attacker, aid, attacker)
	admitAs(cur, attacker, aid, stranger)
	declareAs(cur, attacker, aid, stranger, auditMaxInt64-lifetimeGrossValue)

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, attacker, aid)
	uassert.Equal(t, auditMaxInt64, lifetimeGrossValue, "the attacker's close pins the display counter at the limit")

	uassert.NotAborts(t, cur, func() { closeAs(cur, honestConv, hid) },
		"an honest Close must still work once the lifetime counter is at the limit")
	uassert.Equal(t, auditMaxInt64, lifetimeGrossValue, "the counter saturates; it does not wrap")
	uassert.True(t, strings.Contains(Render(""), "at least "+itoa(auditMaxInt64)),
		"a saturated counter is shown as a lower bound")

	lifetimeGrossValue, lifetimeNetValue = savedGross, savedNet
}

// The saturating add itself, at and around the limit.
func TestAudit202612_SaturatingAdd(t *testing.T) {
	uassert.Equal(t, int64(7), saturatingAdd(3, 4))
	uassert.Equal(t, auditMaxInt64, saturatingAdd(auditMaxInt64-1, 1))
	uassert.Equal(t, auditMaxInt64, saturatingAdd(auditMaxInt64-1, 2))
	uassert.Equal(t, auditMaxInt64, saturatingAdd(auditMaxInt64, auditMaxInt64))
	uassert.Equal(t, "5", atLeast(5))
	uassert.Equal(t, "at least "+itoa(auditMaxInt64), atLeast(auditMaxInt64))
}

// W2D-3. The all-uppercase spelling of a real address passes IsValid but
// is a different address value; v1 admitted it and the member's credit was
// stranded. v2 refuses it, and refuses a string that is no address at all.
func TestAudit202612_W2D3_AdmitRefusesNonCanonicalAddresses(cur realm, t *testing.T) {
	begin()
	up := address(strings.ToUpper(string(partyB)))
	if !up.IsValid() || up == partyB {
		t.Fatalf("control: the uppercase spelling must pass IsValid and differ from the lowercase one")
	}
	id := openAs(cur, convenor1, "canonical members")
	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "member must be a valid address, written in lowercase", func() {
		Admit(cross(cur), id, up)
	})
	uassert.AbortsWithMessage(t, cur, "member must be a valid address, written in lowercase", func() {
		Admit(cross(cur), id, address("g1-not-an-address"))
	})
	uassert.False(t, IsMember(id, up))
	// The lowercase spelling is still admitted, and is the same account.
	admitAs(cur, convenor1, id, partyB)
	uassert.True(t, IsMember(id, partyB))
}

// W3D-3. v1 admitted this realm's own address; credit owed to it was
// claimable by nobody. v2 refuses it.
func TestAudit202612_W3D3_AdmitRefusesThisRealm(cur realm, t *testing.T) {
	begin()
	conv := testutils.TestAddress("a12selfconv")
	id := openAs(cur, conv, "self member")
	testing.SetRealm(testing.NewUserRealm(conv))
	uassert.AbortsWithMessage(t, cur, "this realm cannot be a member", func() {
		Admit(cross(cur), id, Address())
	})
	uassert.False(t, IsMember(id, Address()))
}

// W6D-3. A label carrying "|" must not open new cells in the Sets index:
// the row keeps exactly its six columns and its real state.
func TestAudit202612_W6D3_LabelCannotSpoofIndexColumns(cur realm, t *testing.T) {
	begin()
	conv := testutils.TestAddress("a12labelconv")
	id := openAs(cur, conv, "Q4 | settled | 99 | 123456789 | 1")

	var row string
	for _, line := range strings.Split(Render(""), "\n") {
		if strings.HasPrefix(line, "| ["+itoa(id)+"](") {
			row = line
		}
	}
	if row == "" {
		t.Fatalf("row for set %d not found", id)
	}
	// Split as a GFM table does: on pipes not preceded by a backslash.
	cells := []string{}
	cell := ""
	for i := 0; i < len(row); i++ {
		if row[i] == '|' && (i == 0 || row[i-1] != '\\') {
			cells = append(cells, strings.TrimSpace(cell))
			cell = ""
			continue
		}
		cell += string(row[i])
	}
	cells = cells[1:]
	uassert.Equal(t, 6, len(cells), "the row keeps exactly the header's six columns: "+row)
	uassert.Equal(t, "open", cells[2], "the state column shows the set's real state")
	uassert.Equal(t, "0", cells[4], "the gross column shows the real gross")
}
