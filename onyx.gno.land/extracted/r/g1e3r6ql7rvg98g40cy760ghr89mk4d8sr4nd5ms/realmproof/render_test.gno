package realmproof

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestRenderEmptyShowsWelcome(cur realm, t *testing.T) {
	// Swap in empty indexes to render a fresh registry, then restore.
	savedTargets, savedAtts := byTarget, attestations
	byTarget, attestations = avl.Tree{}, avl.Tree{}
	out := Render("")
	byTarget, attestations = savedTargets, savedAtts

	uassert.True(t, strings.Contains(out, "# RealmProof"), out)
	uassert.True(t, strings.Contains(out, "No attestations yet"), out)
	uassert.True(t, strings.Contains(out, "## How it works"), out)
	uassert.True(t, strings.Contains(out, "$help&func=Attest"), "has an Attest tx link")
	uassert.False(t, strings.Contains(out, "| Realm / package |"), "no table when empty")
}

func TestRenderIndexSortedByCount(cur realm, t *testing.T) {
	// "many" gets 3 attestations, "few" gets 1.
	for _, who := range []address{alice, bob, carol} {
		testing.SetOriginSend(deposit(MinDeposit))
		testing.SetRealm(testing.NewUserRealm(who))
		Attest(cross(cur), "gno.land/r/demo/rendermany", VerdictSafe, hashA, "")
	}
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	Attest(cross(cur), "gno.land/r/demo/renderfew", VerdictUnsafe, hashA, "")

	out := Render("")
	iMany := strings.Index(out, "("+detailLink("gno.land/r/demo/rendermany")+")")
	iFew := strings.Index(out, "("+detailLink("gno.land/r/demo/renderfew")+")")
	uassert.True(t, iMany > 0 && iFew > 0, out)
	uassert.True(t, iMany < iFew, "more-attested target listed first")
	uassert.True(t, strings.Contains(out, "("+selfPath+":gno.land/r/demo/rendermany)"), "links to detail page")
	uassert.True(t, strings.Contains(out, "| [gno\\.land/r/demo/rendermany]("+selfPath+":gno.land/r/demo/rendermany) | 3 | 3 | 0 | **+3**"), out)
}

func TestRenderTargetDetail(cur realm, t *testing.T) {
	target := "gno.land/r/demo/renderdetail"
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Attest(cross(cur), target, VerdictSafe, hashA, "**bold** | [x](http://evil)")
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(bob))
	Attest(cross(cur), target, VerdictUnsafe, hashB, "reentrancy in Withdraw")
	testing.SetOriginSend(deposit(MinDeposit))
	testing.SetRealm(testing.NewUserRealm(carol))
	Attest(cross(cur), target, VerdictWarning, hashA, "")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	Revoke(cross(cur), id)

	// accepts the full path and the short "/r/..." form
	out := Render(target)
	uassert.Equal(t, out, Render("r/demo/renderdetail"))

	uassert.True(t, strings.Contains(out, "## Score: **-1** (+0 / -1)"), out)
	uassert.True(t, strings.Contains(out, "✅ 0 safe · ⚠️ 1 warning · ⛔ 1 unsafe · 1 revoked"), out)
	uassert.True(t, strings.Contains(out, "`"+alice.String()+"`"), "attester shown")
	uassert.True(t, strings.Contains(out, "`"+bob.String()+"`"), "attester shown")
	uassert.True(t, strings.Contains(out, "`"+hashB+"`"), "evidence hash shown")
	uassert.True(t, strings.Contains(out, "reentrancy in Withdraw"), out)
	uassert.True(t, strings.Contains(out, "### ~~#"+strconv.FormatUint(id, 10)+" ✅ safe~~ (revoked)"), out)
	uassert.True(t, strings.Contains(out, "[Open gno\\.land/r/demo/renderdetail](/r/demo/renderdetail)"), out)
	// user-supplied note must not inject markdown (bold, table pipes, links)
	uassert.False(t, strings.Contains(out, "**bold**"), out)
	uassert.False(t, strings.Contains(out, "[x](http://evil)"), out)
	uassert.True(t, strings.Contains(out, "> \\*\\*bold\\*\\*"), "note is quoted and escaped")
	// newest first
	uassert.True(t, strings.Index(out, "reentrancy in Withdraw") < strings.Index(out, "bold"), "newest first")
}

func TestRenderUnknownAndInvalidTarget(cur realm, t *testing.T) {
	out := Render("gno.land/r/demo/never-attested")
	uassert.True(t, strings.Contains(out, "No attestations yet for this path"), out)
	uassert.True(t, strings.Contains(out, "target=gno.land%2Fr%2Fdemo%2Fnever-attested"), "prefilled attest link")

	out = Render("gno.land/x/``` bad")
	uassert.True(t, strings.Contains(out, "not an attestable path"), out)
	uassert.False(t, strings.Contains(out, "gnokey maketx"), "no code block for invalid paths")
}
