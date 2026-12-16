package certs

import (
	"strings"
	"testing"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	hero  = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	other = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

func TestIssueOnlyFromIssuer(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/fake"))
	uassert.AbortsWithMessage(t, cur, "only "+issuer+" may issue certificates", func() {
		Issue(cross(cur), hero, "act1", "Act I")
	})
	testing.SetRealm(testing.NewUserRealm(hero))
	uassert.AbortsWithMessage(t, cur, "only "+issuer+" may issue certificates", func() {
		Issue(cross(cur), hero, "act1", "Act I")
	})
}

func TestIssueAndRead(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm(issuer))
	tid := Issue(cross(cur), hero, "act2", "Act II · The Inner Halls")
	uassert.Equal(t, "act2:"+hero.String(), tid)
	uassert.True(t, Has(hero, "act2"))
	uassert.False(t, Has(other, "act2"))
	uassert.Equal(t, int64(1), BalanceOf(hero))
	uassert.Equal(t, hero, OwnerOf(tid))
	uassert.True(t, strings.HasPrefix(TokenURI(tid), "data:image/svg+xml;base64,"))
	c, ok := Get(tid)
	uassert.True(t, ok)
	uassert.Equal(t, "act2", c.Kind)

	uassert.AbortsWithMessage(t, cur, "certificate "+tid+" was already issued", func() {
		Issue(cross(cur), hero, "act2", "Act II · The Inner Halls")
	})
	uassert.True(t, strings.Contains(Render(""), "Act II · The Inner Halls"))
	uassert.True(t, strings.Contains(Render("cert/"+tid), "Soulbound"))
	uassert.True(t, strings.Contains(Render("holder/"+hero.String()), "cert/"+tid))
	uassert.True(t, strings.Contains(Render("holder/<script>"), "That is not an address"))
}

// Even the ledger cannot move a certificate: the soulbound extension vetoes it.
func TestSoulbound(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm(issuer))
	tid := Issue(cross(cur), hero, "act3", "Act III · The Deep")
	uassert.PanicsWithMessage(t, cur, "certificates are soulbound", func() {
		ledger.TransferFrom(hero, hero, other, grc721.TokenID(tid))
	})
}

func TestSetIssuer(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "ownable: caller is not owner", func() {
		SetIssuer(cross(cur), "gno.land/r/someone/fake")
	})
}
