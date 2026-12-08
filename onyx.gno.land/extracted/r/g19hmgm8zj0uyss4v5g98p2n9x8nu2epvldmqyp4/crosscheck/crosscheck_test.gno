package crosscheck

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
	mallory = testutils.TestAddress("mallory")
)

func resetState(admin address) {
	owner = admin
	pendingOwner = ""
	auditors.Set(admin.String(), true)
}

func TestRegisterAuditVerified(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/hardened_vault"
	RegisterAudit(cross(cur), pkg, "sha256:abcdef1234567890", 100, 0, 0, 0, 0, "All 8 Phase-3 checks passed")

	rec := GetRecord(pkg)
	uassert.True(t, rec != nil)
	uassert.Equal(t, StatusVerified, rec.Status)
	uassert.Equal(t, 100, rec.Score)
	uassert.Equal(t, 1, rec.Revision)
	uassert.Equal(t, alice, rec.Auditor)
}

func TestRegisterAuditWarnAndBlockVerdicts(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	warnPkg := "gno.land/r/demo/warn_realm"
	RegisterAudit(cross(cur), warnPkg, "sha256:1111222233334444", 84, 0, 1, 0, 0, "1 high finding")
	uassert.Equal(t, StatusWarn, GetRecord(warnPkg).Status)

	blockPkg := "gno.land/r/demo/vuln_vault"
	RegisterAudit(cross(cur), blockPkg, "sha256:9999888877776666", 20, 2, 2, 1, 1, "Confused deputy + reentrancy")
	uassert.Equal(t, StatusBlock, GetRecord(blockPkg).Status)
}

func TestUnauthorizedAuditorPanics(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(mallory))

	uassert.AbortsWithMessage(t, cur, "crosscheck: caller is not an authorized auditor", func() {
		RegisterAudit(cross(cur), "gno.land/r/demo/fake", "sha256:abcdef1234567890", 100, 0, 0, 0, 0, "forged")
	})
}

func TestAuthorizeAndRevokeAuditor(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.False(t, IsAuthorizedAuditor(bob))
	AuthorizeAuditor(cross(cur), bob, true)
	uassert.True(t, IsAuthorizedAuditor(bob))

	testing.SetRealm(testing.NewUserRealm(bob))
	RegisterAudit(cross(cur), "gno.land/r/demo/by_bob", "sha256:2222333344445555", 96, 0, 0, 0, 1, "Clean except minor lint")
	uassert.Equal(t, bob, GetRecord("gno.land/r/demo/by_bob").Auditor)

	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeAuditor(cross(cur), bob, false)
	uassert.False(t, IsAuthorizedAuditor(bob))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "crosscheck: auditor authorization revoked", func() {
		RegisterAudit(cross(cur), "gno.land/r/demo/by_bob", "sha256:2222333344445555", 100, 0, 0, 0, 0, "revoked")
	})
}

func TestTwoStepOwnershipTransfer(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	ProposeOwner(cross(cur), bob)
	uassert.Equal(t, bob, PendingOwner())
	uassert.Equal(t, alice, Owner())

	// Mallory cannot hijack pending transfer
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "crosscheck: caller is not pending owner", func() {
		AcceptOwnership(cross(cur))
	})

	// Bob completes handshake
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptOwnership(cross(cur))
	uassert.Equal(t, bob, Owner())
	uassert.Equal(t, address(""), PendingOwner())
}

func TestChallengeAuditMarksDisputed(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/disputed_pool"
	RegisterAudit(cross(cur), pkg, "sha256:aaaa1111bbbb2222", 98, 0, 0, 0, 0, "Initial audit")

	// Any community user can challenge with a counterexample
	testing.SetRealm(testing.NewUserRealm(charlie))
	ChallengeAudit(cross(cur), pkg, "GNO-03", "Seed 42 step 19 reentrancy counterexample")

	rec := GetRecord(pkg)
	uassert.Equal(t, StatusDisputed, rec.Status)
	uassert.True(t, rec.ChallengeOpen)

	ch := GetChallenge(pkg)
	uassert.True(t, ch != nil)
	uassert.Equal(t, charlie, ch.Challenger)
	uassert.Equal(t, "GNO-03", ch.RuleID)
	uassert.False(t, ch.Resolved)
}

func TestResolveChallengeUpheldDowngradesToBlock(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/upheld_pool"
	RegisterAudit(cross(cur), pkg, "sha256:cccc3333dddd4444", 95, 0, 0, 0, 0, "Initial pass")

	testing.SetRealm(testing.NewUserRealm(charlie))
	ChallengeAudit(cross(cur), pkg, "GNO-01", "OriginCaller phish PoC verified")

	testing.SetRealm(testing.NewUserRealm(alice))
	ResolveChallenge(cross(cur), pkg, true, "Confirmed confused-deputy exploit")

	rec := GetRecord(pkg)
	uassert.Equal(t, StatusBlock, rec.Status)
	uassert.Equal(t, 0, rec.Score)
	uassert.Equal(t, 1, rec.Critical)
	uassert.False(t, rec.ChallengeOpen)
}

func TestResolveChallengeDismissedRestoresStatus(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/dismissed_pool"
	RegisterAudit(cross(cur), pkg, "sha256:eeee5555ffff6666", 100, 0, 0, 0, 0, "Initial pass")

	testing.SetRealm(testing.NewUserRealm(charlie))
	ChallengeAudit(cross(cur), pkg, "GNO-06", "False alarm division check")

	testing.SetRealm(testing.NewUserRealm(alice))
	ResolveChallenge(cross(cur), pkg, false, "Denominator is guarded on line 42")

	rec := GetRecord(pkg)
	uassert.Equal(t, StatusVerified, rec.Status)
	uassert.Equal(t, 100, rec.Score)
	uassert.False(t, rec.ChallengeOpen)
}

func TestInvalidInputsRejected(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "crosscheck: targetPkg must start with gno.land/", func() {
		RegisterAudit(cross(cur), "invalid/pkg", "sha256:abcdef1234567890", 90, 0, 0, 0, 0, "bad pkg")
	})
	uassert.AbortsWithMessage(t, cur, "crosscheck: digest must be a sha256:<hex> attestation hash", func() {
		RegisterAudit(cross(cur), "gno.land/r/demo/x", "md5:123", 90, 0, 0, 0, 0, "bad digest")
	})
	uassert.AbortsWithMessage(t, cur, "crosscheck: score must be between 0 and 100", func() {
		RegisterAudit(cross(cur), "gno.land/r/demo/x", "sha256:abcdef1234567890", 140, 0, 0, 0, 0, "bad score")
	})
}

func TestBadgeSVGAndMarkdownDataURI(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/badge_test"
	RegisterAudit(cross(cur), pkg, "sha256:1234567890abcdef", 99, 0, 0, 0, 0, "Verified realm")

	rawSVG := GetBadgeSVG(pkg)
	uassert.True(t, strings.Contains(rawSVG, "<svg"))
	uassert.True(t, strings.Contains(rawSVG, "VERIFIED 99/100"))
	uassert.True(t, strings.Contains(rawSVG, "#059669"))

	md := GetBadgeMarkdown(pkg)
	uassert.True(t, strings.Contains(md, "data:image/svg+xml;base64,"))
}

func TestRenderRoutesAndHomeLedger(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/renderrealm"
	RegisterAudit(cross(cur), pkg, "sha256:777788889999aaaa", 100, 0, 0, 0, 0, "Verified clean")

	home := Render("")
	uassert.True(t, strings.Contains(home, "CrossCheck"))
	uassert.True(t, strings.Contains(home, "renderrealm"))

	badgePage := Render("badge/" + pkg)
	uassert.True(t, strings.Contains(badgePage, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(badgePage, "GetBadgeMarkdown"))

	detail := Render("audit/" + pkg)
	uassert.True(t, strings.Contains(detail, "777788889999aaaa"))
	uassert.True(t, strings.Contains(detail, "VERIFIED"))
}

func TestRenderSanitizesInjectedMarkdown(cur realm, t *testing.T) {
	resetState(alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	pkg := "gno.land/r/demo/xss_check"
	RegisterAudit(cross(cur), pkg, "sha256:1234123412341234", 90, 0, 0, 0, 1, "Note | <script>alert(1)</script>")

	detail := Render("audit/" + pkg)
	uassert.True(t, strings.Contains(detail, "Audit Report"))
	uassert.False(t, strings.Contains(detail, "<script>alert(1)</script>"))
}
