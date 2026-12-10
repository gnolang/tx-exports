package crosscheck

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-khanglvm001/auditcheck/v0"
)

const (
	hashA = "1111111111111111111111111111111111111111111111111111111111111111"
	hashB = "2222222222222222222222222222222222222222222222222222222222222222"
	hashC = "3333333333333333333333333333333333333333333333333333333333333333"
	hashD = "4444444444444444444444444444444444444444444444444444444444444444"
)

var (
	auditor1 = testutils.TestAddress("auditor1")
	auditor2 = testutils.TestAddress("auditor2")
	auditor3 = testutils.TestAddress("auditor3")
	outsider = testutils.TestAddress("outsider")
)

func reset() {
	reports = avl.Tree{}
	byRealm = avl.Tree{}
	latestByRealm = avl.Tree{}
	byAuditor = avl.Tree{}
	lastID = 0
	activeCount = 0
	revokedCount = 0
	endorsementCount = 0
	testing.SetOriginSend(nil)
}

func TestSubmitAndQueryLatest(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	id := SubmitAttestation(
		cross(cur),
		"gno.land/r/nym-khanglvm001/crosscheck",
		hashA, hashB, "0.1.0",
		0, 0, 0, 0, 14500, "Clean self-dogfood audit",
	)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, AttestationCount())

	r := GetReport(id)
	uassert.True(t, r != nil)
	uassert.Equal(t, "A", r.Grade())
	uassert.Equal(t, auditor1, r.Auditor)

	latest := GetLatestReport("gno.land/r/nym-khanglvm001/crosscheck")
	uassert.True(t, latest != nil)
	uassert.Equal(t, id, latest.ID)

	total, active, revoked, realms, endorsements := Stats()
	uassert.Equal(t, 1, total)
	uassert.Equal(t, 1, active)
	uassert.Equal(t, 0, revoked)
	uassert.Equal(t, 1, realms)
	uassert.Equal(t, 0, endorsements)
}

func TestSubmitFromCodeRealmUsesPreviousRealm(cur realm, t *testing.T) {
	reset()
	// Confused-deputy defense: a DAO realm calling SubmitAttestation is attributed
	// to that realm's own address via cur.Previous().Address(), not OriginCaller().
	daoRealm := testing.NewCodeRealm("gno.land/r/demo/security_dao")
	testing.SetRealm(daoRealm)
	id := SubmitAttestation(
		cross(cur),
		"gno.land/r/demo/target",
		hashA, hashB, "0.1.0",
		0, 0, 1, 0, 8000, "DAO automated scan",
	)
	r := GetReport(id)
	uassert.Equal(t, daoRealm.Address(), r.Auditor)
	uassert.Equal(t, "B", r.Grade())
}

func TestRejectsAttachedCoinsOnDirectUserCall(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100)})
	uassert.AbortsWithMessage(t, cur, ErrNoCoins, func() {
		SubmitAttestation(cross(cur), "gno.land/r/demo/app", hashA, hashB, "0.1.0", 0, 0, 0, 0, 100, "x")
	})
	testing.SetOriginSend(nil)
	id := SubmitAttestation(cross(cur), "gno.land/r/demo/app", hashA, hashB, "0.1.0", 0, 0, 0, 0, 100, "x")

	testing.SetRealm(testing.NewUserRealm(auditor2))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 50)})
	uassert.AbortsWithMessage(t, cur, ErrNoCoins, func() {
		EndorseAttestation(cross(cur), id)
	})
	testing.SetOriginSend(nil)
}

func TestEndorseAttestationRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	id := SubmitAttestation(cross(cur), "gno.land/r/demo/app", hashA, hashB, "0.1.0", 0, 0, 0, 0, 5000, "ok")

	// Self-endorse blocked.
	uassert.AbortsWithMessage(t, cur, auditcheck.ErrSelfEndorse.Error(), func() {
		EndorseAttestation(cross(cur), id)
	})

	// Peer endorse succeeds.
	testing.SetRealm(testing.NewUserRealm(auditor2))
	EndorseAttestation(cross(cur), id)
	uassert.Equal(t, 1, len(GetReport(id).Endorsers))

	// Duplicate endorse blocked.
	uassert.AbortsWithMessage(t, cur, auditcheck.ErrAlreadyEndorsed.Error(), func() {
		EndorseAttestation(cross(cur), id)
	})

	// Second peer succeeds.
	testing.SetRealm(testing.NewUserRealm(auditor3))
	EndorseAttestation(cross(cur), id)
	uassert.Equal(t, 2, len(GetReport(id).Endorsers))

	_, _, _, _, endorsements := Stats()
	uassert.Equal(t, 2, endorsements)
}

func TestRevokeAttestationAuthAndLatestFallback(cur realm, t *testing.T) {
	reset()
	pkg := "gno.land/r/demo/vault"
	testing.SetRealm(testing.NewUserRealm(auditor1))
	id1 := SubmitAttestation(cross(cur), pkg, hashA, hashB, "0.1.0", 0, 1, 0, 0, 4000, "v1 audit")
	id2 := SubmitAttestation(cross(cur), pkg, hashC, hashD, "0.1.0", 0, 0, 0, 0, 4200, "v2 audit")
	uassert.Equal(t, id2, GetLatestReport(pkg).ID)

	// Outsider cannot revoke.
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, auditcheck.ErrNotAuditor.Error(), func() {
		RevokeAttestation(cross(cur), id2, "malicious")
	})

	// Original auditor revokes v2 -> latest falls back to active v1.
	testing.SetRealm(testing.NewUserRealm(auditor1))
	RevokeAttestation(cross(cur), id2, "wrong commit hash")
	uassert.True(t, GetReport(id2).Revoked)
	uassert.Equal(t, id1, GetLatestReport(pkg).ID)

	// Revoking v1 too removes active latest entry.
	RevokeAttestation(cross(cur), id1, "deprecated")
	uassert.True(t, GetLatestReport(pkg) == nil)

	total, active, revoked, realms, _ := Stats()
	uassert.Equal(t, 2, total)
	uassert.Equal(t, 0, active)
	uassert.Equal(t, 2, revoked)
	uassert.Equal(t, 0, realms)
}

func TestRevokeAndEndorseNotFound(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	uassert.AbortsWithMessage(t, cur, ErrNotFound, func() {
		RevokeAttestation(cross(cur), 99, "none")
	})
	uassert.AbortsWithMessage(t, cur, ErrNotFound, func() {
		EndorseAttestation(cross(cur), 0)
	})
	uassert.True(t, GetReport(0) == nil)
}

func TestSubmitValidationRejectsInvalidFields(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	uassert.AbortsWithMessage(t, cur, auditcheck.ErrInvalidPkgPath.Error(), func() {
		SubmitAttestation(cross(cur), "invalid/path", hashA, hashB, "0.1.0", 0, 0, 0, 0, 100, "ok")
	})
	uassert.AbortsWithMessage(t, cur, auditcheck.ErrInvalidDigest.Error(), func() {
		SubmitAttestation(cross(cur), "gno.land/r/demo/app", "badhash", hashB, "0.1.0", 0, 0, 0, 0, 100, "ok")
	})
	uassert.AbortsWithMessage(t, cur, auditcheck.ErrSummaryTooLong.Error(), func() {
		SubmitAttestation(cross(cur), "gno.land/r/demo/app", hashA, hashB, "0.1.0", 0, 0, 0, 0, 100, strings.Repeat("x", 241))
	})
}

func TestRenderHomeRealmAuditorReportAndMarkdownEscaping(cur realm, t *testing.T) {
	reset()
	empty := Render("")
	uassert.True(t, strings.Contains(empty, "# CrossCheck Audit Attestation Registry"), empty)
	uassert.True(t, strings.Contains(empty, "No active attestations yet"), empty)

	testing.SetRealm(testing.NewUserRealm(auditor1))
	id := SubmitAttestation(
		cross(cur),
		"gno.land/r/nym-khanglvm001/milestonevault",
		hashA, hashB, "0.1.0",
		0, 0, 0, 1, 51997,
		"Checked **bold** <gno-form> | pipe",
	)
	testing.SetRealm(testing.NewUserRealm(auditor2))
	EndorseAttestation(cross(cur), id)

	home := Render("")
	uassert.True(t, strings.Contains(home, "gno.land/r/nym-khanglvm001/milestonevault"), home)
	uassert.True(t, strings.Contains(home, "Grade A"), home)

	realmPage := Render("realm/gno.land/r/nym-khanglvm001/milestonevault")
	uassert.True(t, strings.Contains(realmPage, "Audit history"), realmPage)
	uassert.True(t, strings.Contains(realmPage, `\*`), realmPage)
	uassert.False(t, strings.Contains(realmPage, "<gno-form>"), "raw gno tag must be escaped")

	audPage := Render("auditor/" + auditor1.String())
	uassert.True(t, strings.Contains(audPage, auditor1.String()), audPage)
	uassert.True(t, strings.Contains(audPage, "#1"), audPage)

	repPage := Render("report/1")
	uassert.True(t, strings.Contains(repPage, "Endorse attestation"), repPage)
	uassert.True(t, strings.Contains(repPage, hashA), repPage)
	uassert.True(t, strings.Contains(repPage, "Peer endorsements (1)"), repPage)

	uassert.True(t, strings.Contains(Render("guide"), "crosscheck attest-cmd"))
	uassert.True(t, strings.Contains(Render("realm/bad"), "Invalid package path"))
	uassert.True(t, strings.Contains(Render("auditor/nope"), "Invalid auditor address"))
	uassert.True(t, strings.Contains(Render("report/999"), "Attestation not found"))
	uassert.True(t, strings.Contains(Render("unknown"), "Page not found"))
}

func TestRenderPaginationBounds(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	for i := 1; i <= 25; i++ {
		pkg := "gno.land/r/demo/app" + strconv.Itoa(i)
		SubmitAttestation(cross(cur), pkg, hashA, hashB, "0.1.0", 0, 0, 0, 0, 1000, "scan")
	}

	page1 := Render("?page=1&size=10")
	uassert.True(t, strings.Contains(page1, "#25"), "newest attestation on page 1")
	uassert.False(t, strings.Contains(page1, "| [#10]"), "older attestation paged out of page 1")
	uassert.True(t, strings.Contains(page1, "Next page"), "next page link shown")

	page2 := Render("?page=2&size=10")
	uassert.True(t, strings.Contains(page2, "#15"), "page 2 shows next slice")
}

func TestRenderJSONSnapshots(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	SubmitAttestation(cross(cur), "gno.land/r/demo/app", hashA, hashB, "0.1.0", 0, 0, 0, 0, 5000, `Clean "ok" <tag>`)

	js := Render("json")
	uassert.True(t, strings.Contains(js, `"total":1`), js)
	uassert.True(t, strings.Contains(js, `"grade":"A"`), js)
	uassert.True(t, strings.Contains(js, `\"ok\" \u003ctag\u003e`), js)

	one := Render("json/realm/gno.land/r/demo/app")
	uassert.True(t, strings.Contains(one, `"pkg_path":"gno.land/r/demo/app"`), one)

	missing := Render("json/realm/gno.land/r/demo/missing")
	uassert.Equal(t, `{"error":"attestation not found"}`, missing)
}

func TestCannotEndorseRevokedOrDoubleRevoke(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(auditor1))
	id := SubmitAttestation(cross(cur), "gno.land/r/demo/app", hashA, hashB, "0.1.0", 0, 0, 0, 0, 2000, "initial")
	RevokeAttestation(cross(cur), id, "superseded")

	uassert.AbortsWithMessage(t, cur, auditcheck.ErrAlreadyRevoked.Error(), func() {
		RevokeAttestation(cross(cur), id, "again")
	})

	testing.SetRealm(testing.NewUserRealm(auditor2))
	uassert.AbortsWithMessage(t, cur, auditcheck.ErrAlreadyRevoked.Error(), func() {
		EndorseAttestation(cross(cur), id)
	})

	repPage := Render("report/1")
	uassert.True(t, strings.Contains(repPage, "Revoked"), repPage)
	uassert.False(t, strings.Contains(repPage, "Endorse attestation"), "revoked report hides actions")
}

func TestMultipleRealmsIsolationAndPurePackageAttestation(cur realm, t *testing.T) {
	reset()
	pkgP := "gno.land/p/nym-khanglvm001/auditcheck/v0"
	pkgR := "gno.land/r/nym-khanglvm001/crosscheck"

	testing.SetRealm(testing.NewUserRealm(auditor1))
	idP := SubmitAttestation(cross(cur), pkgP, hashA, hashB, "0.1.0", 0, 0, 0, 0, 9500, "pure package clean")
	testing.SetRealm(testing.NewUserRealm(auditor2))
	idR := SubmitAttestation(cross(cur), pkgR, hashC, hashD, "0.1.0", 0, 0, 0, 0, 14000, "realm clean")

	uassert.Equal(t, idP, GetLatestReport(pkgP).ID)
	uassert.Equal(t, idR, GetLatestReport(pkgR).ID)
	uassert.Equal(t, auditor1, GetLatestReport(pkgP).Auditor)
	uassert.Equal(t, auditor2, GetLatestReport(pkgR).Auditor)

	total, active, revoked, realms, _ := Stats()
	uassert.Equal(t, 2, total)
	uassert.Equal(t, 2, active)
	uassert.Equal(t, 0, revoked)
	uassert.Equal(t, 2, realms)
}
