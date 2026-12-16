package cachet

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	realmAddr = chain.PackageAddress("gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet")
	sender    = address("g1d4skcmr0wfu47h6lta047h6lta047h6lz9cwc9") // testutils "mallory": just a sender here
)

// mailTime returns the t= of a vector, so tests run at a matching block time.
func mailTime(name string) int64 {
	hs, err := dkim.ParseHeaders(vecMail[name])
	if err != nil {
		panic(err)
	}
	for _, h := range hs {
		if strings.EqualFold(h.Name, "dkim-signature") {
			s, err := dkim.ParseSignature(h)
			if err != nil {
				panic(err)
			}
			return s.Timestamp
		}
	}
	panic("no signature")
}

func setTime(t int64) {
	testing.SetContext(testing.Context{Time: time.Unix(t, 0), Height: 100})
}

// reset wipes realm state and seeds the vector keys (but not uni.edu, so
// tests can exercise an unknown key).
func reset(cur realm, withUni bool) {
	keys, drops, badges, byEmail, byDomain = avl.Tree{}, avl.Tree{}, avl.Tree{}, avl.Tree{}, avl.Tree{}
	nextDropID, stats, feed = 1, Stats{}, nil
	setTime(mailTime("alice") + 3600)
	for _, k := range vecKeys {
		if k[0] == "uni.edu" && !withUni {
			continue
		}
		seed(k[0], k[1], k[2], admin)
	}
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

func fund(amount int64) {
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", amount}})
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
}

func noSend() { testing.SetOriginSend(nil) }

// ---------------------------------------------------------------- seeded keys

func TestSeededKeysParse(cur realm, t *testing.T) {
	// init() ran with the real provider keys; all must be active RSA keys.
	// (reset() is not called here on purpose.)
	for _, id := range []string{"gmail.com/20251104", "github.com/pf2023", "outlook.com/selector1", "outlook.com/selector2", "proton.me/protonmail", "proton.me/protonmail2"} {
		v := keys.Get(id)
		if v == nil {
			t.Errorf("missing seeded key %s", id)
			continue
		}
		k := v.(*KeyEntry)
		uassert.Equal(t, KeyActive, k.Status, id)
		uassert.Equal(t, TierSeeded, k.Tier, id)
		uassert.True(t, k.bits >= 1024, id)
	}
}

// ---------------------------------------------------------------- badges

func TestBadgeFlow(cur realm, t *testing.T) {
	reset(cur, false)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	ClaimBadge(cross(cur), vecMail["alice"])

	uassert.True(t, HasDomain(vecAlice, "example.com"))
	uassert.True(t, HasDomain(vecAlice, "EXAMPLE.com"))
	uassert.False(t, HasDomain(vecAlice, "ample.com"))
	uassert.False(t, HasDomain(vecAlice, "mail.example.com"))
	uassert.True(t, HasDomainSuffix(vecAlice, ".com"))
	uassert.True(t, HasDomainSuffix(vecAlice, "com"))
	uassert.False(t, HasDomainSuffix(vecAlice, ".edu"))
	uassert.False(t, HasDomainSuffix(vecAlice, ""))
	uassert.Equal(t, "example.com", DomainOf(vecAlice))
	uassert.Equal(t, TierSeeded, BadgeTier(vecAlice))
	uassert.Equal(t, 1, DomainCount("example.com"))
	uassert.Equal(t, "", DomainOf(vecBob))

	// Subdomain badge counts for the parent domain.
	testing.SetRealm(testing.NewUserRealm(vecBob))
	ClaimBadge(cross(cur), vecMail["bob"])
	uassert.Equal(t, "mail.example.com", DomainOf(vecBob))
	uassert.True(t, HasDomain(vecBob, "example.com"))

	// A forwarded or replied-to message ("Fwd: cachet:g1… (claim)") is not a
	// proof: an auto-reply to a stranger's message would otherwise count.
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "signed Subject must be exactly", func() { ClaimBadge(cross(cur), vecMail["alice_upper"]) })
	uassert.Equal(t, "example.com", DomainOf(vecAlice))
	// Ed25519-signed proof.
	ClaimBadge(cross(cur), vecMail["alice_ed25519"])
	uassert.Equal(t, "example.com/ed", getBadge(vecAlice).KeyRef)
	uassert.Equal(t, 2, badges.Size())

	RevokeBadge(cross(cur))
	uassert.Equal(t, "", DomainOf(vecAlice))
	uassert.Equal(t, 0, DomainCount("example.com"))
	uassert.Equal(t, 1, badges.Size())
}

func TestBadgeAttacks(cur realm, t *testing.T) {
	reset(cur, false)

	// Bob replays Alice's email: the signed Subject names Alice.
	testing.SetRealm(testing.NewUserRealm(vecBob))
	uassert.AbortsContains(t, cur, "signed Subject must be exactly", func() { ClaimBadge(cross(cur), vecMail["alice"]) })

	// Alice edits the Subject to her own address: the signature breaks.
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "verification failed", func() { ClaimBadge(cross(cur), vecMail["alice_tampered"]) })

	// Subject not covered by h=.
	uassert.AbortsContains(t, cur, "Subject must be covered", func() { ClaimBadge(cross(cur), vecMail["alice_no_subject"]) })

	// No key registered for uni.edu.
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	uassert.AbortsContains(t, cur, "no known key", func() { ClaimBadge(cross(cur), vecMail["carol_edu"]) })

	// Garbage.
	uassert.AbortsContains(t, cur, "dkim:", func() { ClaimBadge(cross(cur), "Subject: hi\r\n") })

	// Stale email.
	setTime(mailTime("alice") + MaxEmailAge + 10)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "older than 30 days", func() { ClaimBadge(cross(cur), vecMail["alice"]) })

	// Email from the future.
	setTime(mailTime("alice") - MaxClockSkew - 10)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "in the future", func() { ClaimBadge(cross(cur), vecMail["alice"]) })

	uassert.Equal(t, 0, badges.Size())
}

func TestOneBadgePerMailbox(cur realm, t *testing.T) {
	reset(cur, false)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	ClaimBadge(cross(cur), vecMail["alice"])
	// Alice emails a proof naming Bob: Bob takes over the mailbox's badge.
	testing.SetRealm(testing.NewUserRealm(vecBob))
	ClaimBadge(cross(cur), vecMail["alice_names_bob"])
	uassert.Equal(t, "example.com", DomainOf(vecBob))
	uassert.Equal(t, "", DomainOf(vecAlice))
	uassert.Equal(t, 1, badges.Size())
	uassert.Equal(t, 1, DomainCount("example.com"))
}

func TestMailboxID(t *testing.T) {
	uassert.Equal(t, "alice@example.com", mailboxID("alice+news@example.com"))
	uassert.Equal(t, "a.b@example.com", mailboxID("a.b@example.com"))
	uassert.Equal(t, "ab@gmail.com", mailboxID("a.b+x@googlemail.com"))
	uassert.Equal(t, "+x@example.com", mailboxID("+x@example.com"))
}

// ---------------------------------------------------------------- drops

const salt = "00112233445566778899aabbccddeeff"

func TestDropFlow(cur realm, t *testing.T) {
	reset(cur, false)
	commitment := DropCommitment("  Alice@Example.com ", salt)

	testing.SetRealm(testing.NewUserRealm(sender))
	fund(5_000_000)
	id := CreateDrop(cross(cur), commitment, 7, "for the coffee")
	noSend()
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, DropOpen, getDrop(id).Status)

	// Bob has a valid proof, but for the wrong mailbox.
	testing.SetRealm(testing.NewUserRealm(vecBob))
	uassert.AbortsContains(t, cur, "not the drop's recipient", func() { ClaimDrop(cross(cur), id, salt, vecMail["bob"]) })
	// Bob replays Alice's email.
	uassert.AbortsContains(t, cur, "signed Subject must be exactly", func() { ClaimDrop(cross(cur), id, salt, vecMail["alice"]) })

	// Alice with a wrong salt, then a malformed one.
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "not the drop's recipient", func() {
		ClaimDrop(cross(cur), id, "ffffffffffffffffffffffffffffffff", vecMail["alice"])
	})
	uassert.AbortsContains(t, cur, "salt must be", func() { ClaimDrop(cross(cur), id, "xyz", vecMail["alice"]) })

	before := balance(vecAlice)
	ClaimDrop(cross(cur), id, salt, vecMail["alice"])
	uassert.Equal(t, before+5_000_000, balance(vecAlice))
	d := getDrop(id)
	uassert.Equal(t, DropClaimed, d.Status)
	uassert.Equal(t, vecAlice, d.ClaimedBy)
	uassert.Equal(t, "example.com", d.Domain)
	uassert.Equal(t, 1, stats.DropsClaimed)

	uassert.AbortsContains(t, cur, "drop is claimed", func() { ClaimDrop(cross(cur), id, salt, vecMail["alice"]) })
	testing.SetRealm(testing.NewUserRealm(sender))
	uassert.AbortsContains(t, cur, "drop is claimed", func() { RefundDrop(cross(cur), id) })
}

func TestDropRefund(cur realm, t *testing.T) {
	reset(cur, false)
	testing.SetRealm(testing.NewUserRealm(sender))
	fund(20_000)
	id := CreateDrop(cross(cur), DropCommitment("bob@mail.example.com", salt), 1, "")
	noSend()

	uassert.AbortsContains(t, cur, "has not expired", func() { RefundDrop(cross(cur), id) })
	setTime(mailTime("alice") + 3600 + 2*86400)
	testing.SetRealm(testing.NewUserRealm(vecBob))
	uassert.AbortsContains(t, cur, "only the sender", func() { RefundDrop(cross(cur), id) })
	uassert.AbortsContains(t, cur, "drop expired", func() { ClaimDrop(cross(cur), id, salt, vecMail["bob"]) })

	testing.SetRealm(testing.NewUserRealm(sender))
	before := balance(sender)
	RefundDrop(cross(cur), id)
	uassert.Equal(t, before+20_000, balance(sender))
	uassert.Equal(t, DropRefunded, getDrop(id).Status)
}

func TestCreateDropValidation(cur realm, t *testing.T) {
	reset(cur, false)
	c := DropCommitment("a@example.com", salt)
	testing.SetRealm(testing.NewUserRealm(sender))
	fund(100)
	uassert.AbortsContains(t, cur, "send at least", func() { CreateDrop(cross(cur), c, 7, "") })
	fund(20_000)
	uassert.AbortsContains(t, cur, "commitment must be", func() { CreateDrop(cross(cur), "abc", 7, "") })
	uassert.AbortsContains(t, cur, "commitment must be", func() { CreateDrop(cross(cur), strings.ToUpper(c), 7, "") })
	uassert.AbortsContains(t, cur, "expiresInDays", func() { CreateDrop(cross(cur), c, 0, "") })
	uassert.AbortsContains(t, cur, "expiresInDays", func() { CreateDrop(cross(cur), c, 366, "") })
	uassert.AbortsContains(t, cur, "memo too long", func() { CreateDrop(cross(cur), c, 7, strings.Repeat("x", 141)) })
	testing.SetOriginSend(chain.Coins{{"uatom", 20_000}})
	uassert.AbortsContains(t, cur, "only ugnot", func() { CreateDrop(cross(cur), c, 7, "") })

	// An intermediary code realm must not be able to spend the origin send.
	fund(20_000)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	uassert.AbortsContains(t, cur, "called directly by a user", func() { CreateDrop(cross(cur), c, 7, "") })
	noSend()
}

// ---------------------------------------------------------------- key registry

func TestWitnessedKey(cur realm, t *testing.T) {
	reset(cur, false)
	uni := vecKeys[2]

	testing.SetRealm(testing.NewUserRealm(vecCarol))
	fund(ProposalBond - 1)
	uassert.AbortsContains(t, cur, "proposal bond", func() { ProposeKey(cross(cur), uni[0], uni[1], uni[2]) })
	fund(ProposalBond)
	uassert.AbortsContains(t, cur, "invalid domain", func() { ProposeKey(cross(cur), "nodot", uni[1], uni[2]) })
	uassert.AbortsContains(t, cur, "dkim:", func() { ProposeKey(cross(cur), uni[0], uni[1], "v=DKIM1; p=AAAA") })
	// A domain with seeded keys is managed from DNS: no witnessed selectors for it.
	uassert.AbortsContains(t, cur, "seeded from DNS", func() { ProposeKey(cross(cur), "Example.com", "extra", uni[2]) })
	// Nor below it (a subdomain badge passes HasDomain for the parent) ...
	uassert.AbortsContains(t, cur, "seeded from DNS", func() { ProposeKey(cross(cur), "evil.example.com", "s1", uni[2]) })
	// ... nor above it (a parent key would sign for the seeded subdomain).
	seededSub := newKeyEntry("cs.parent-test.org", "s1", uni[2])
	seededSub.Tier, seededSub.Status = TierSeeded, KeyActive
	putKey(seededSub)
	uassert.AbortsContains(t, cur, "seeded from DNS", func() { ProposeKey(cross(cur), "parent-test.org", "s1", uni[2]) })
	// Selectors are DNS labels only, so they can't break the Markdown pages.
	for _, sel := range []string{"x`|**urgent**", "a[b](c)", "a b", "a/b", ".lead", "trail."} {
		uassert.AbortsContains(t, cur, "invalid selector", func() { ProposeKey(cross(cur), uni[0], sel, uni[2]) })
	}
	ProposeKey(cross(cur), uni[0], uni[1], uni[2])
	noSend()
	uassert.AbortsContains(t, cur, "already registered", func() {
		fund(ProposalBond)
		ProposeKey(cross(cur), "UNI.edu", "S1", uni[2])
	})
	noSend()

	// Pending keys verify nothing.
	uassert.AbortsContains(t, cur, "no known key", func() { ClaimBadge(cross(cur), vecMail["carol_edu"]) })
	uassert.AbortsContains(t, cur, "witness window", func() { ActivateKey(cross(cur), uni[0], uni[1]) })

	setTime(mailTime("alice") + 3600 + WitnessWindow + 1)
	before := balance(vecCarol)
	testing.SetRealm(testing.NewUserRealm(vecBob)) // anyone can activate
	ActivateKey(cross(cur), uni[0], uni[1])
	uassert.Equal(t, before+ProposalBond, balance(vecCarol))

	testing.SetRealm(testing.NewUserRealm(vecCarol))
	ClaimBadge(cross(cur), vecMail["carol_edu"])
	uassert.Equal(t, "cs.uni.edu", DomainOf(vecCarol))
	uassert.Equal(t, TierWitnessed, BadgeTier(vecCarol))
	uassert.Equal(t, TierWitnessed, KeyTier("UNI.edu/S1"))
	uassert.Equal(t, TierSeeded, KeyTier("example.com/rsa2048"))
	uassert.Equal(t, "", KeyTier("nosuch.example/x"))
	uassert.Equal(t, 64, len(BadgeMailbox(vecCarol)))
	uassert.Equal(t, "", BadgeMailbox(vecBob))
	uassert.True(t, HasDomainSuffix(vecCarol, ".edu"))
	uassert.True(t, HasDomain(vecCarol, "uni.edu"))
}

func TestDisputedKey(cur realm, t *testing.T) {
	reset(cur, false)
	uni := vecKeys[2]
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	fund(ProposalBond)
	ProposeKey(cross(cur), uni[0], uni[1], uni[2])

	testing.SetRealm(testing.NewUserRealm(vecBob))
	fund(ProposalBond)
	DisputeKey(cross(cur), uni[0], uni[1])
	noSend()
	uassert.Equal(t, KeyDisputed, getKey(uni[0], uni[1]).Status)

	setTime(mailTime("alice") + 3600 + WitnessWindow + 1)
	uassert.AbortsContains(t, cur, "not pending", func() { ActivateKey(cross(cur), uni[0], uni[1]) })
	uassert.AbortsContains(t, cur, "admin only", func() { ResolveDispute(cross(cur), uni[0], uni[1], false) })

	before := balance(vecBob)
	testing.SetRealm(testing.NewUserRealm(admin))
	ResolveDispute(cross(cur), uni[0], uni[1], false)
	uassert.Equal(t, before+2*ProposalBond, balance(vecBob))
	uassert.Equal(t, KeyRevoked, getKey(uni[0], uni[1]).Status)
}

func TestAdminOnly(cur realm, t *testing.T) {
	reset(cur, false)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "admin only", func() { SeedKey(cross(cur), "x.com", "s", vecKeys[0][2]) })
	uassert.AbortsContains(t, cur, "admin only", func() { RevokeKey(cross(cur), "example.com", "rsa2048") })
	uassert.AbortsContains(t, cur, "admin only", func() { TransferAdmin(cross(cur), vecAlice) })
	uassert.AbortsContains(t, cur, "admin only", func() { SetWebApp(cross(cur), "https://evil.test") })

	testing.SetRealm(testing.NewUserRealm(admin))
	RevokeKey(cross(cur), "example.com", "rsa2048")
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "no known key", func() { ClaimBadge(cross(cur), vecMail["alice"]) })
}

// ---------------------------------------------------------------- reads

func TestVerifyHeaders(cur realm, t *testing.T) {
	reset(cur, false)
	from, key, errMsg := VerifyHeaders(vecMail["alice"])
	uassert.Equal(t, "", errMsg)
	uassert.Equal(t, "alice@example.com", from)
	uassert.Equal(t, "example.com/rsa2048", key)
	_, _, errMsg = VerifyHeaders(vecMail["alice_tampered"])
	uassert.True(t, strings.Contains(errMsg, "verification failed"), errMsg)
	uassert.Equal(t, 0, stats.Verifications) // VerifyHeaders changes nothing
}

func TestRenderAndJSON(cur realm, t *testing.T) {
	reset(cur, false)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	ClaimBadge(cross(cur), vecMail["alice"])
	testing.SetRealm(testing.NewUserRealm(sender))
	fund(1_500_000)
	CreateDrop(cross(cur), DropCommitment("x@example.com", salt), 7, `say "hi"`)
	noSend()

	home := Render("")
	for _, want := range []string{"# Cachet", "Live", "1.5 GNOT", "@example.com", "drop #1 created"} {
		uassert.True(t, strings.Contains(home, want), "home lacks "+want)
	}
	uassert.True(t, strings.Contains(Render("drop/1"), "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(Render("drop/1"), "open"))
	uassert.True(t, strings.Contains(Render("drop/99"), "not found"))
	uassert.True(t, strings.Contains(Render("badge/"+vecAlice.String()), "@example.com"))
	uassert.True(t, strings.Contains(Render("badge/"+vecBob.String()), "no badge"))
	uassert.True(t, strings.Contains(Render("domain/example.com"), vecAlice.String()))
	uassert.True(t, strings.Contains(Render("keys"), "dig TXT rsa2048._domainkey.example.com"))
	uassert.True(t, strings.Contains(Render("docs"), "HasDomain"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))

	uassert.True(t, strings.Contains(DropJSON(1), `"memo":"say \"hi\""`), DropJSON(1))
	uassert.Equal(t, "null", DropJSON(2))
	uassert.True(t, strings.Contains(BadgeJSON(vecAlice), `"domain":"example.com"`))
	uassert.True(t, strings.Contains(StatsJSON(), `"drops":1`), StatsJSON())
	uassert.True(t, strings.Contains(KeysJSON(), `"selector":"rsa2048"`))
	uassert.True(t, strings.Contains(DomainsJSON(), `{"domain":"example.com","count":1}`))
	uassert.True(t, strings.Contains(FeedJSON(), `"kind":"drop"`))
	uassert.True(t, strings.Contains(DropsBySenderJSON(sender), `"id":1`))
}

func TestGnot(t *testing.T) {
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "0.01 GNOT", gnot(10_000))
	uassert.Equal(t, "2.5 GNOT", gnot(2_500_000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
}

func TestMarkdownEscape(t *testing.T) {
	uassert.Equal(t, `\[click\]\(https://evil\.example\)`, md("[click](https://evil.example)"))
	uassert.Equal(t, `\#\# hi \!\[x\]\(y\)`, md("## hi ![x](y)"))
}
