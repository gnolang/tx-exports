package edufaucet

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

func TestFaucet(cur realm, t *testing.T) {
	hs, _ := dkim.ParseHeaders(carolMail)
	sig, _ := dkim.ParseSignature(hs[0])
	testing.SetContext(testing.Context{Time: time.Unix(sig.Timestamp+60, 0), Height: 10})

	faucet := chain.PackageAddress("gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/edufaucet")
	testing.IssueCoins(faucet, chain.Coins{{"ugnot", 5_000_000}})

	// Carol has no badge yet.
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	uassert.False(t, Eligible(vecCarol))
	uassert.AbortsContains(t, cur, "Cachet badge", func() { Claim(cross(cur)) })

	// The admin seeds the university's key; Carol proves her email.
	testing.SetRealm(testing.NewUserRealm(cachet.Admin()))
	cachet.SeedKey(cross(cur), "uni.edu", "s1", uniKeyTXT)
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	cachet.ClaimBadge(cross(cur), carolMail)
	uassert.True(t, Eligible(vecCarol))

	before := banker.NewReadonlyBanker().GetCoins(vecCarol).AmountOf("ugnot")
	Claim(cross(cur))
	uassert.Equal(t, before+Amount, banker.NewReadonlyBanker().GetCoins(vecCarol).AmountOf("ugnot"))
	uassert.AbortsContains(t, cur, "already claimed", func() { Claim(cross(cur)) })
	uassert.Equal(t, 1, claims)

	// Carol moves her badge to a second wallet: the weekly limit follows the mailbox.
	testing.SetRealm(testing.NewUserRealm(vecBob))
	cachet.ClaimBadge(cross(cur), carolMailForBob)
	uassert.True(t, Eligible(vecBob))
	uassert.False(t, Eligible(vecCarol))
	uassert.AbortsContains(t, cur, "already claimed this week", func() { Claim(cross(cur)) })
	testing.SetContext(testing.Context{Time: time.Unix(sig.Timestamp+60+Period, 0), Height: 20})
	Claim(cross(cur))
	uassert.Equal(t, 2, claims)
}

func TestDonate(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	testing.SetOriginSend(chain.Coins{{"ugnot", 2_000_000}})
	Donate(cross(cur))
	uassert.Equal(t, int64(2_000_000), donated)

	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "send some ugnot", func() { Donate(cross(cur)) })
}
