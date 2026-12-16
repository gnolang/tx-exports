package escrow

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

var (
	realmAddr = chain.PackageAddress("gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/escrow")
	vecCarol  = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94")
)

func mailTime(name string) int64 {
	hs, _ := dkim.ParseHeaders(vecMail[name][0])
	for _, h := range hs {
		if strings.ToLower(h.Name) == "dkim-signature" {
			s, err := dkim.ParseSignature(h)
			if err != nil {
				panic(err)
			}
			return s.Timestamp
		}
	}
	panic("no signature")
}

func setTime(t int64) { testing.SetContext(testing.Context{Time: time.Unix(t, 0), Height: 100}) }

func balance(a address) int64 { return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot") }

func fund(amount int64) {
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", amount}})
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
}

// setup resets the realm, seeds the example.com test key in Cachet's registry
// once, and sets the clock an hour before the notifications were signed.
func setup(cur realm) {
	escrows, byFunder, byPayee, nextID, stats = avl.Tree{}, avl.Tree{}, avl.Tree{}, 1, Stats{}
	if _, _, err := cachet.VerifyHeaders(vecMail["merged"][0]); strings.Contains(err, "no known key") {
		testing.SetRealm(testing.NewUserRealm(cachet.Admin()))
		cachet.SeedKey(cross(cur), "example.com", "rsa2048", exampleKeyTXT)
	}
	setTime(mailTime("merged") - 3600)
}

const phrase = "Merged #7 into"

// canon does what a submitter does before calling Release: canonicalize the
// raw body as the signature's c= says, and find the phrase in it.
func canon(headers, raw string) (string, int) {
	c := "relaxed"
	if strings.Contains(headers, "c=simple/simple") {
		c = "simple"
	}
	b := canonBody(raw, c)
	return b, strings.Index(b, phrase)
}

func check(id uint64, headers, raw string) string {
	b, at := canon(headers, raw)
	return Check(id, headers, b, at)
}

func release(cur realm, id uint64, headers, raw string) {
	b, at := canon(headers, raw)
	Release(cross(cur), id, headers, b, at)
}

// bounty: Alice pays Bob when PR #7 of acme/widgets is merged.
func bounty(cur realm, days int) uint64 {
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	fund(5_000_000)
	id := CreateEscrow(cross(cur), vecBob, "Widgets PR #7", "example.com", "notifications@example.com",
		"[acme/widgets]\n(PR #7)", "<acme/widgets/pull/7/issue_event/", "Merged #7 into", days)
	testing.SetOriginSend(nil)
	return id
}

func TestReleaseOnMerge(cur realm, t *testing.T) {
	setup(cur)
	id := bounty(cur, 30)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(5_000_000), stats.Locked)

	setTime(mailTime("merged") + 60)
	m := vecMail["merged"]
	uassert.Equal(t, "", check(id, m[0], m[1]))

	// Anyone can submit; the money goes to Bob.
	testing.SetRealm(testing.NewUserRealm(vecCarol))
	before := balance(vecBob)
	release(cur, id, m[0], m[1])
	uassert.Equal(t, before+5_000_000, balance(vecBob))
	e := getEscrow(id)
	uassert.Equal(t, StatusReleased, e.Status)
	uassert.Equal(t, "example.com/rsa2048", e.Proof.Key)
	uassert.Equal(t, "notifications@example.com", e.Proof.From)
	uassert.Equal(t, "Re: [acme/widgets] Add widgets (PR #7)", e.Proof.Subject)
	uassert.Equal(t, vecCarol, e.Proof.Submitter)
	uassert.Equal(t, int64(0), stats.Locked)
	uassert.Equal(t, int64(5_000_000), stats.Paid)

	uassert.AbortsContains(t, cur, "already released", func() { release(cur, id, m[0], m[1]) })
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	setTime(mailTime("merged") + 31*day)
	uassert.AbortsContains(t, cur, "already released", func() { Refund(cross(cur), id) })
	uassert.Equal(t, "this escrow is already released", check(id, m[0], m[1]))

	uassert.True(t, strings.HasPrefix(EscrowJSON(id), `{"id":1,"funder":"`+vecAlice.String()))
	uassert.True(t, strings.Contains(EscrowsJSON(vecBob), `"status":"released"`))
	uassert.Equal(t, EscrowsJSON(vecBob), EscrowsJSON(vecAlice))
	uassert.Equal(t, "[]", EscrowsJSON(vecCarol))
	uassert.True(t, strings.Contains(Render("1"), "## Released"))
	uassert.True(t, strings.Contains(Render(""), "Widgets PR \\#7"))
}

func TestCanonicalizationVariants(cur realm, t *testing.T) {
	setup(cur)
	id := bounty(cur, 30)
	setTime(mailTime("merged") + 60)
	for _, name := range []string{"merged", "merged_simple", "merged_qp", "merged_spaces", "merged_folded"} {
		m := vecMail[name]
		uassert.Equal(t, "", check(id, m[0], m[1]), name)
		// A client that saved the message with bare LF line endings.
		uassert.Equal(t, "", check(id, m[0], strings.ReplaceAll(m[1], "\r\n", "\n")), name+" (LF)")
	}
}

func TestImpostors(cur realm, t *testing.T) {
	setup(cur)
	id := bounty(cur, 30)
	setTime(mailTime("merged") + 60)
	m := vecMail["merged"]
	cases := []struct{ name, headers, body, want string }{
		// A comment whose text copies the merge notification: right thread, wrong Message-ID.
		{"comment", vecMail["comment"][0], vecMail["comment"][1], "Message-ID does not contain"},
		// User "xacme" merges PR #7 of xacme/widgets, titled "[acme/widgets] fix": the Subject
		// and body match, but the Message-ID condition starts with "<acme/", so it does not.
		{"look-alike repository", vecMail["lookalike"][0], vecMail["lookalike"][1], "Message-ID does not contain"},
		{"closed without merging", vecMail["closed"][0], vecMail["closed"][1], "body does not contain"},
		{"another PR", vecMail["other_pr"][0], vecMail["other_pr"][1], "Subject does not contain"},
		{"body edited after signing", vecMail["tampered_body"][0], vecMail["tampered_body"][1], "body hash"},
		{"merge headers, closed body", m[0], vecMail["closed"][1], "body hash"},
		{"phrase appended to the body", m[0], m[1] + "Merged #7 into main.\r\n", "body hash"},
		{"Message-ID not signed", vecMail["msgid_unsigned"][0], vecMail["msgid_unsigned"][1], "Message-ID, covered"},
		{"headers tampered", strings.Replace(m[0], "(PR #7)", "(PR #8)", 1), m[1], "email rejected"},
		{"two signatures", m[0] + vecMail["closed"][0][:strings.Index(vecMail["closed"][0], "MIME-Version")], m[1], "exactly one DKIM-Signature"},
		{"injected second Subject", "Subject: (PR #7) [acme/widgets]\r\n" + vecMail["other_pr"][0], vecMail["other_pr"][1], "exactly one Subject"},
	}
	for _, c := range cases {
		got := check(id, c.headers, c.body)
		uassert.True(t, strings.Contains(got, c.want), c.name+": got "+got)
	}
	// The body must be submitted canonicalized, and the phrase found where claimed.
	raw := vecMail["merged_spaces"]
	uassert.True(t, strings.Contains(Check(id, raw[0], raw[1], 0), "body hash"), "raw body")
	b, at := canon(m[0], m[1])
	uassert.Equal(t, "", Check(id, m[0], b, at))
	uassert.True(t, strings.Contains(Check(id, m[0], b, at+1), "at the given offset"), "wrong offset")
	uassert.True(t, strings.Contains(Check(id, m[0], b, -1), "at the given offset"), "negative offset")
	uassert.True(t, strings.Contains(Check(id, m[0], b, len(b)), "at the given offset"), "offset past the end")

	// Emails signed before the escrow existed, or after its deadline, don't count.
	setTime(mailTime("merged") + ClockSkew + 1)
	early := bounty(cur, 30)
	uassert.Equal(t, "this email was signed before the escrow was created", check(early, m[0], m[1]))
	setTime(mailTime("merged") - 2*day)
	late := bounty(cur, 1)
	setTime(mailTime("merged") + 60)
	uassert.Equal(t, "this email was signed after the escrow's deadline", check(late, m[0], m[1]))

	// A different domain's condition is not met by example.com's signature.
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	fund(1_000_000)
	other := CreateEscrow(cross(cur), vecBob, "", "github.com", "", "(PR #7)", "", "", 30)
	testing.SetOriginSend(nil)
	uassert.Equal(t, "signed by example.com, not github.com", check(other, m[0], m[1]))

	testing.SetRealm(testing.NewUserRealm(vecCarol))
	uassert.AbortsContains(t, cur, "Message-ID does not contain", func() {
		release(cur, id, vecMail["comment"][0], vecMail["comment"][1])
	})
	uassert.Equal(t, StatusOpen, getEscrow(id).Status)
}

func TestRefundAfterDeadline(cur realm, t *testing.T) {
	setup(cur)
	id := bounty(cur, 1)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	uassert.AbortsContains(t, cur, "deadline has not passed", func() { Refund(cross(cur), id) })
	setTime(mailTime("merged") + day)
	testing.SetRealm(testing.NewUserRealm(vecBob))
	uassert.AbortsContains(t, cur, "only the funder", func() { Refund(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	before := balance(vecAlice)
	Refund(cross(cur), id)
	uassert.Equal(t, before+5_000_000, balance(vecAlice))
	uassert.Equal(t, StatusRefunded, getEscrow(id).Status)
	uassert.Equal(t, 1, stats.Refunded)
	m := vecMail["merged"]
	uassert.AbortsContains(t, cur, "already refunded", func() { release(cur, id, m[0], m[1]) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(vecAlice))
	create := func(amount int64, payee address, title, domain, from, subject, msgID, body string, days int) func() {
		return func() {
			fund(amount)
			CreateEscrow(cross(cur), payee, title, domain, from, subject, msgID, body, days)
		}
	}
	uassert.AbortsContains(t, cur, "lock at least", create(1, vecBob, "", "example.com", "", "x", "", "", 30))
	uassert.AbortsContains(t, cur, "invalid payee", create(1_000_000, address("g1nope"), "", "example.com", "", "x", "", "", 30))
	uassert.AbortsContains(t, cur, "between 1 and 365", create(1_000_000, vecBob, "", "example.com", "", "x", "", "", 0))
	uassert.AbortsContains(t, cur, "mail domain", create(1_000_000, vecBob, "", "example", "", "x", "", "", 30))
	uassert.AbortsContains(t, cur, "mail domain", create(1_000_000, vecBob, "", "a@example.com", "", "x", "", "", 30))
	uassert.AbortsContains(t, cur, "describe the email", create(1_000_000, vecBob, "", "example.com", "", " \n ", "", "", 30))
	uassert.AbortsContains(t, cur, "address at the domain", create(1_000_000, vecBob, "", "example.com", "bot@evil.test", "x", "", "", 30))
	uassert.AbortsContains(t, cur, "control characters", create(1_000_000, vecBob, "", "example.com", "", "x", "", "a\x00b", 30))
	uassert.AbortsContains(t, cur, "too long", create(1_000_000, vecBob, strings.Repeat("t", 141), "example.com", "", "x", "", "", 30))
	uassert.AbortsContains(t, cur, "at most 5", create(1_000_000, vecBob, "", "example.com", "", "a\nb\nc\nd\ne\nf", "", "", 30))
	uassert.Equal(t, 0, stats.Escrows)

	// Subdomain senders are allowed when the condition names them.
	create(1_000_000, vecBob, "ok", "Example.COM", "Bot@Mail.Example.com", "", "", "hello", 30)()
	e := getEscrow(1)
	uassert.Equal(t, "example.com", e.Cond.Domain)
	uassert.Equal(t, "bot@mail.example.com", e.Cond.From)
}

func TestCanonBody(t *testing.T) {
	uassert.Equal(t, "\r\n", canonBody("", "simple"))
	uassert.Equal(t, "", canonBody("", "relaxed"))
	uassert.Equal(t, "\r\n", canonBody("\r\n\r\n", "simple"))
	uassert.Equal(t, "a  b \r\n", canonBody("a  b \r\n\r\n", "simple"))
	uassert.Equal(t, "a b\r\n", canonBody("a \t b \t\r\n \r\n", "relaxed"))
	uassert.Equal(t, "a\r\n\r\nb\r\n", canonBody("a\n\nb", "relaxed"))
}
