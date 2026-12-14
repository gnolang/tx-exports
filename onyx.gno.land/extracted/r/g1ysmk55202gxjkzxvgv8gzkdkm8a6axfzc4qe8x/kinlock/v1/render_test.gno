package kinlock

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func contains(t *testing.T, s, sub string) {
	t.Helper()
	if !strings.Contains(s, sub) {
		t.Errorf("expected %q in:\n%s", sub, s)
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	id := family(cur)
	cid := idStr(id)

	contains(t, Render(""), "voice-clone scammer")
	contains(t, Render(""), "Sharma family")

	page := Render("c/" + cid)
	contains(t, page, "## Balance: 100 GNOT")
	contains(t, page, "| @son |")
	contains(t, page, "func=StartCheck")
	contains(t, page, "Up to **5 GNOT**")

	testing.SetRealm(testing.NewUserRealm(son))
	rid := RequestWithdraw(cross(cur), id, 50*gnotU, "hospital *now*")
	rp := Render("c/" + cid + "/r/" + idStr(rid))
	contains(t, rp, "**50 GNOT** to @son's own wallet")
	contains(t, rp, "func=Approve")
	contains(t, rp, "unlocks in 2 min")
	uassert.False(t, strings.Contains(rp, "hospital *now*"), "reason must be escaped")

	testing.SetRealm(testing.NewUserRealm(mom))
	chk := StartCheck(cross(cur), id, son)
	cp := Render("c/" + cid + "/check/" + idStr(chk))
	contains(t, cp, "⏳ Waiting for @son")
	testing.SkipHeights(11 * 12)
	contains(t, Render("c/"+cid+"/check/"+idStr(chk)), "❌ Not confirmed. Do not send money.")

	contains(t, Render("u/"+son.String()), "Sharma family")
	contains(t, Render("c/999"), "Not found")
	contains(t, Render("c/abc/r/x"), "Not found")
	contains(t, Render("audit"), "tracked=")
}

func TestDur(t *testing.T) {
	uassert.Equal(t, "6 hours", dur(6*3600*1e9))
	uassert.Equal(t, "2 min", dur(120*1e9))
	uassert.Equal(t, "1 day 3 hours", dur((27*3600)*1e9))
	uassert.Equal(t, "45 sec", dur(45*1e9))
}
