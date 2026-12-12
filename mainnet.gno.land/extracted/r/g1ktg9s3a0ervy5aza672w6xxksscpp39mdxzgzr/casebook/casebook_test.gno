package casebook

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const self = "gno.land/r/g1ktg9s3a0ervy5aza672w6xxksscpp39mdxzgzr/casebook"

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func reset() {
	entries = avl.NewTree()
	bySig = avl.NewTree()
	nextID = 1
	collected = 0
}

// sends sets the ugnot the next calls send; testing.SetRealm has to stay in
// the test function itself, so each test sets the caller's realm there.
func sends(addr address, amount int64) {
	testing.SetOriginCaller(addr)
	if amount == 0 {
		testing.SetOriginSend(chain.Coins{})
	} else {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amount)))
	}
}

func TestAddAndLookup(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	id := Add(cross(cur), "panic|gno.land/r/x/vault|vault: Withdraw: not_owner: N", "only the owner may withdraw", "call it from the owner key")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, Count())

	got := Lookup("panic|gno.land/r/x/vault|vault: Withdraw: not_owner: N")
	urequire.True(t, got != "", "lookup found nothing")
	uassert.True(t, strings.Contains(got, `"id":1`), got)
	uassert.True(t, strings.Contains(got, `"explanation":"only the owner may withdraw"`), got)
	uassert.True(t, strings.Contains(got, `"author":"`+alice.String()+`"`), got)
	uassert.Equal(t, "", Lookup("unknown|nothing"))
}

func TestLookupPrefersVotes(cur realm, t *testing.T) {
	reset()
	sig := "out_of_gas"
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	Add(cross(cur), sig, "first explanation", "first fix")
	testing.SetRealm(testing.NewUserRealm(bob))
	sends(bob, AddFee)
	second := Add(cross(cur), sig, "better explanation", "better fix")
	uassert.True(t, strings.Contains(Lookup(sig), `"id":1`), "a tie keeps the oldest")

	testing.SetRealm(testing.NewUserRealm(carol))
	sends(carol, AddFee)
	uassert.Equal(t, 1, Vote(cross(cur), second))
	uassert.True(t, strings.Contains(Lookup(sig), `"id":2`), "the voted entry wins")
}

func TestVoteRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	id := Add(cross(cur), "sig", "e", "f")

	uassert.AbortsWithMessage(t, cur, self+": Vote: own_entry: authors cannot vote for their own entry", func() {
		Vote(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	sends(bob, AddFee)
	uassert.Equal(t, 1, Vote(cross(cur), id))
	uassert.AbortsWithMessage(t, cur, self+": Vote: already_voted: "+bob.String()+" already voted for entry #1", func() {
		Vote(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, self+": Vote: no_such_entry: no casebook entry #9", func() {
		Vote(cross(cur), 9)
	})
}

func TestEditOnlyByAuthor(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	id := Add(cross(cur), "sig", "old", "old fix")

	testing.SetRealm(testing.NewUserRealm(bob))
	sends(bob, AddFee)
	uassert.AbortsWithMessage(t, cur, self+": Edit: not_author: only "+alice.String()+" may edit entry #1", func() {
		Edit(cross(cur), id, "hijacked", "hijacked")
	})
	uassert.True(t, strings.Contains(Get(id), `"explanation":"old"`), "a rejected edit changes nothing")

	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	Edit(cross(cur), id, "new", "new fix")
	uassert.True(t, strings.Contains(Get(id), `"explanation":"new"`), Get(id))
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	uassert.AbortsWithMessage(t, cur, self+": Add: empty_signature: signature must not be empty", func() {
		Add(cross(cur), "  ", "e", "f")
	})
	uassert.AbortsWithMessage(t, cur, self+": Add: empty_fix: fix must not be empty", func() {
		Add(cross(cur), "sig", "e", "")
	})
	uassert.AbortsWithMessage(t, cur, self+": Add: bad_signature: signature must be one line", func() {
		Add(cross(cur), "a\tb", "e", "f")
	})
	long := strings.Repeat("x", MaxSignature+1)
	uassert.AbortsWithMessage(t, cur, self+": Add: signature_too_long: signature is 241 bytes, the limit is 240", func() {
		Add(cross(cur), long, "e", "f")
	})
	uassert.Equal(t, 0, Count())
}

func TestJSONEscaping(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	id := Add(cross(cur), "sig", "say \"hi\"\nnext line", `back\slash`)
	got := Get(id)
	uassert.True(t, strings.Contains(got, `"explanation":"say \"hi\"\nnext line"`), got)
	uassert.True(t, strings.Contains(got, `"fix":"back\\slash"`), got)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "_No entries yet._"))
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	Add(cross(cur), "panic|gno.land/r/x|boom | pipe", "why", "fix [link](evil)")
	list := Render("")
	uassert.True(t, strings.Contains(list, "| [1](./casebook:1) | `panic\\|gno.land/r/x\\|boom \\| pipe` | 0 |"), list)
	one := Render("1")
	uassert.True(t, strings.Contains(one, "# Case #1"), one)
	uassert.True(t, strings.Contains(one, "fix \\[link\\](evil)"), one)
	uassert.True(t, strings.Contains(Render("42"), "# Not found"))
}

func TestAddFee(cur realm, t *testing.T) {
	reset()
	uassert.Equal(t, int64(100000), Fee())

	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, 0)
	uassert.AbortsWithMessage(t, cur, self+": Add: bad_fee: adding a case costs 100000ugnot (0.1 GNOT), sent 0ugnot; use -send 100000ugnot", func() {
		Add(cross(cur), "sig", "e", "f")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee-1)
	uassert.AbortsWithMessage(t, cur, self+": Add: bad_fee: adding a case costs 100000ugnot (0.1 GNOT), sent 99999ugnot; use -send 100000ugnot", func() {
		Add(cross(cur), "sig", "e", "f")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee*2)
	uassert.AbortsWithMessage(t, cur, self+": Add: bad_fee: adding a case costs 100000ugnot (0.1 GNOT), sent 200000ugnot; use -send 100000ugnot", func() {
		Add(cross(cur), "sig", "e", "f")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", AddFee), chain.NewCoin("foo", 1)))
	uassert.AbortsWithMessage(t, cur, self+": Add: bad_fee: send ugnot only, got 1foo", func() {
		Add(cross(cur), "sig", "e", "f")
	})
	uassert.Equal(t, 0, Count())
	uassert.Equal(t, int64(0), Collected())

	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, AddFee)
	Add(cross(cur), "sig", "e", "f")
	testing.SetRealm(testing.NewUserRealm(bob))
	sends(bob, AddFee)
	id := Add(cross(cur), "sig", "e2", "f2")
	uassert.Equal(t, int64(2*AddFee), Collected())

	// Voting and editing stay free.
	testing.SetRealm(testing.NewUserRealm(carol))
	sends(carol, 0)
	uassert.Equal(t, 1, Vote(cross(cur), id))
	testing.SetRealm(testing.NewUserRealm(bob))
	sends(bob, 0)
	Edit(cross(cur), id, "e3", "f3")
}

func TestAddOnlyFromUserCall(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", AddFee)))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/middleman"))
	uassert.AbortsWithMessage(t, cur, self+": Add: not_user_call: call Add directly with gnokey maketx call", func() {
		Add(cross(cur), "sig", "e", "f")
	})
	uassert.Equal(t, 0, Count())
}

func TestWithdraw(cur realm, t *testing.T) {
	reset()
	realmAddr := chain.PackageAddress(self)
	bk := banker.NewReadonlyBanker()

	testing.SetRealm(testing.NewUserRealm(Owner))
	sends(Owner, 0)
	uassert.AbortsWithMessage(t, cur, self+": Withdraw: nothing_to_withdraw: the casebook holds no ugnot", func() {
		Withdraw(cross(cur))
	})

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 3*AddFee)))
	testing.SetRealm(testing.NewUserRealm(alice))
	sends(alice, 0)
	uassert.AbortsWithMessage(t, cur, self+": Withdraw: not_owner: "+alice.String()+" is not the owner", func() {
		Withdraw(cross(cur))
	})
	uassert.Equal(t, int64(3*AddFee), bk.GetCoins(realmAddr).AmountOf("ugnot"))

	before := bk.GetCoins(Owner).AmountOf("ugnot")
	testing.SetRealm(testing.NewUserRealm(Owner))
	sends(Owner, 0)
	uassert.Equal(t, int64(3*AddFee), Withdraw(cross(cur)))
	uassert.Equal(t, int64(0), bk.GetCoins(realmAddr).AmountOf("ugnot"))
	uassert.Equal(t, before+3*AddFee, bk.GetCoins(Owner).AmountOf("ugnot"))
}
