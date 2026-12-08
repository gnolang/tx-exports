package countersign

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
	mal   = testutils.TestAddress("mallory")

	fileA = "2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae" // sha256("foo")
	fileB = "fcde2b2edba56bf408601fb721fe9b5c338d10ee429ea04fae5511b68fbf8fb9" // sha256("bar")
)

func signers(addrs ...address) string {
	parts := []string{}
	for _, a := range addrs {
		parts = append(parts, a.String())
	}
	return strings.Join(parts, ", ")
}

func TestRegisterAndSign(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := Count()
	id := Register(cross(cur), fileA, "Band agreement, 2027 tour", "Splits 40/30/30", signers(bob, carol), 7)
	uassert.Equal(t, before+1, id)
	uassert.Equal(t, "Collecting signatures", StatusOf(id))
	uassert.False(t, IsFullySigned(id))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, "Collecting signatures", Sign(cross(cur), id, "sha256:"+strings.ToUpper(fileA)))
	uassert.True(t, HasSigned(id, bob))
	uassert.False(t, HasSigned(id, carol))

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, "Fully signed", Sign(cross(cur), id, fileA))
	uassert.True(t, IsFullySigned(id))

	ids := Lookup(fileA)
	uassert.True(t, len(ids) >= 1)
	uassert.Equal(t, id, ids[len(ids)-1])

	page := Render("doc/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "# 📄 Band agreement, 2027 tour"), page)
	uassert.True(t, strings.Contains(page, "🟢 Fully signed"), page)
	uassert.True(t, strings.Contains(page, "2 of 2 signatures"), page)
	uassert.True(t, strings.Contains(page, "`"+fileA+"`"), page)
	uassert.True(t, strings.Contains(page, "**completed**"), page)
	uassert.False(t, strings.Contains(page, "func=Sign&id="), page)
}

func TestSignRejections(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileB, "Invoice 1042", "", signers(bob), 0)

	testing.SetRealm(testing.NewUserRealm(mal))
	uassert.AbortsContains(t, cur, "not a signer", func() { Sign(cross(cur), id, fileB) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "does not match", func() { Sign(cross(cur), id, fileA) })
	uassert.AbortsContains(t, cur, "64 hex", func() { Sign(cross(cur), id, "abc") })
	uassert.AbortsContains(t, cur, "not found", func() { Sign(cross(cur), 99999, fileB) })
	Sign(cross(cur), id, fileB)
	uassert.AbortsContains(t, cur, "no longer collecting", func() { Sign(cross(cur), id, fileB) })
}

func TestRegisterValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "64 hex", func() { Register(cross(cur), "xyz", "t", "", signers(bob), 0) })
	uassert.AbortsContains(t, cur, "title is required", func() { Register(cross(cur), fileA, " ", "", signers(bob), 0) })
	uassert.AbortsContains(t, cur, "invalid signer", func() { Register(cross(cur), fileA, "t", "", "g1bogus", 0) })
	uassert.AbortsContains(t, cur, "at least one signer", func() { Register(cross(cur), fileA, "t", "", "", 0) })
	uassert.AbortsContains(t, cur, "signDays", func() { Register(cross(cur), fileA, "t", "", signers(bob), 366) })
	uassert.AbortsContains(t, cur, "signDays", func() { Register(cross(cur), fileA, "t", "", signers(bob), -1) })
}

func TestDeclineFlow(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileA, "Lease, unit 4B", "", signers(bob, carol), 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, "Declined", Decline(cross(cur), id, "rent is wrong | see clause 3"))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "no longer collecting", func() { Sign(cross(cur), id, fileA) })

	page := Render("doc/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "🔴 Declined"), page)
	// the pipe in the reason must not break the table
	uassert.True(t, strings.Contains(page, `rent is wrong \| see clause 3`), page)
}

func TestDeadlineExpiry(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileB, "Offer letter", "", signers(dave), 1)
	uassert.Equal(t, "Collecting signatures", StatusOf(id))
	testing.SkipHeights(17281) // 5s blocks: just over one day
	uassert.Equal(t, "Expired", StatusOf(id))
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsContains(t, cur, "no longer collecting", func() { Sign(cross(cur), id, fileB) })
}

func TestRevokeAndTransfer(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileA, "Board minutes, March", "", signers(bob), 0)

	testing.SetRealm(testing.NewUserRealm(mal))
	uassert.AbortsContains(t, cur, "only the document owner", func() { Revoke(cross(cur), id, "") })
	uassert.AbortsContains(t, cur, "only the document owner", func() { TransferOwnership(cross(cur), id, mal) })

	testing.SetRealm(testing.NewUserRealm(alice))
	TransferOwnership(cross(cur), id, carol)
	uassert.AbortsContains(t, cur, "only the document owner", func() { Revoke(cross(cur), id, "") })

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, "Revoked", Revoke(cross(cur), id, "replaced by a corrected version"))
	uassert.Equal(t, "Revoked", StatusOf(id))
	uassert.AbortsContains(t, cur, "already revoked", func() { Revoke(cross(cur), id, "") })

	page := Render("doc/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "⛔ Revoked"), page)
	uassert.True(t, strings.Contains(page, "replaced by a corrected version"), page)
	uassert.True(t, strings.Contains(page, "**transferred**"), page)
	uassert.True(t, strings.Contains(page, "Registered by"), page)

	// the new owner's page lists the document
	uassert.True(t, strings.Contains(Render("addr/"+carol.String()), "Board minutes, March"))
}

func TestMarkdownInjection(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileB, "# Fake [link](https://evil.example) | x", "line1\n# heading", signers(bob), 0)
	page := Render("doc/" + strconv.Itoa(id))
	uassert.False(t, strings.Contains(page, "[link](https://evil.example)"), page)
	uassert.False(t, strings.Contains(page, "\n# heading"), page)
	home := Render("")
	uassert.False(t, strings.Contains(home, "[link](https://evil.example)"), home)
}

func TestRenderPages(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileA, "Studio rental", "", signers(bob, alice), 30)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# ✍️ Countersign"), home)
	uassert.True(t, strings.Contains(home, "Studio rental"), home)
	uassert.True(t, strings.Contains(home, "countersign$help&func=Register"), home)

	hash := Render("hash/" + strings.ToUpper(fileA))
	uassert.True(t, strings.Contains(hash, "Match found"), hash)
	uassert.True(t, strings.Contains(hash, "Studio rental"), hash)

	none := Render("hash/" + strings.Repeat("0", 64))
	uassert.True(t, strings.Contains(none, "No match"), none)
	uassert.True(t, strings.Contains(Render("hash/nothex"), "Not a SHA-256"))

	inbox := Render("addr/" + bob.String())
	uassert.True(t, strings.Contains(inbox, "## Waiting for this address to sign"), inbox)
	uassert.True(t, strings.Contains(inbox, "Studio rental"), inbox)

	doc := Render("doc/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(doc, "## Respond"), doc)
	uassert.True(t, strings.Contains(doc, "countersign$help&func=Sign&id="+strconv.Itoa(id)), doc)
	uassert.True(t, strings.Contains(doc, "Signing deadline"), doc)

	uassert.True(t, strings.Contains(Render("doc/0"), "Document not found"))
	uassert.True(t, strings.Contains(Render("doc/abc"), "Document not found"))
	uassert.True(t, strings.Contains(Render("addr/nope"), "Not an address"))
	uassert.True(t, strings.Contains(Render("nowhere/at/all"), "Not found"))
}

func TestRenderHasNoAngleBracketPlaceholders(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileB, "Angle bracket check", "", signers(bob), 0)
	pages := map[string]string{
		"home":    Render(""),
		"doc":     Render("doc/" + strconv.Itoa(id)),
		"hash":    Render("hash/" + fileB),
		"nomatch": Render("hash/" + fileA),
		"addr":    Render("addr/" + bob.String()),
		"missing": Render("doc/99999"),
		"bad":     Render("nowhere"),
	}
	for name, page := range pages {
		uassert.False(t, strings.Contains(page, "<"), name+": '<' in rendered markdown")
		uassert.False(t, strings.Contains(page, "> ") && strings.Contains(page, " <"), name+": angle brackets")
		uassert.False(t, strings.Contains(page, "&lt;"), name+": escaped '<' in rendered markdown")
	}
	doc := pages["doc"]
	uassert.True(t, strings.Contains(doc, "Run `sha256sum agreement.pdf` (macOS: `shasum -a 256 agreement.pdf`)"), doc)
	uassert.True(t, strings.Contains(pages["home"], "`countersign:hash/SHA256`"), pages["home"])
}

func TestUserTextAngleBracketsAreEscaped(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), fileA, "Deal <b>bold</b>", "note <i>x</i> & <script>", signers(bob), 0)
	page := Render("doc/" + strconv.Itoa(id))
	uassert.False(t, strings.Contains(page, "<b>"), page)
	uassert.False(t, strings.Contains(page, "<i>"), page)
	uassert.False(t, strings.Contains(page, "<script>"), page)
	uassert.True(t, strings.Contains(page, `Deal \<b\>bold\</b\>`), page)
	uassert.True(t, strings.Contains(page, `\<i\>x\</i\>`), page)
	uassert.True(t, strings.Contains(page, `\<script\>`), page)
}
