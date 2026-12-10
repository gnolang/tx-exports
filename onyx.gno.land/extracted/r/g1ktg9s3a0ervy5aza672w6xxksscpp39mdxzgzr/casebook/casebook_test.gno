package casebook

import (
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
}

func TestAddAndLookup(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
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
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Add(cross(cur), sig, "first explanation", "first fix")
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	second := Add(cross(cur), sig, "better explanation", "better fix")
	uassert.True(t, strings.Contains(Lookup(sig), `"id":1`), "a tie keeps the oldest")

	testing.SetOriginCaller(carol)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, 1, Vote(cross(cur), second))
	uassert.True(t, strings.Contains(Lookup(sig), `"id":2`), "the voted entry wins")
}

func TestVoteRules(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Add(cross(cur), "sig", "e", "f")

	uassert.AbortsWithMessage(t, cur, self+": Vote: own_entry: authors cannot vote for their own entry", func() {
		Vote(cross(cur), id)
	})
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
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
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Add(cross(cur), "sig", "old", "old fix")

	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, self+": Edit: not_author: only "+alice.String()+" may edit entry #1", func() {
		Edit(cross(cur), id, "hijacked", "hijacked")
	})
	uassert.True(t, strings.Contains(Get(id), `"explanation":"old"`), "a rejected edit changes nothing")

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Edit(cross(cur), id, "new", "new fix")
	uassert.True(t, strings.Contains(Get(id), `"explanation":"new"`), Get(id))
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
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
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Add(cross(cur), "sig", "say \"hi\"\nnext line", `back\slash`)
	got := Get(id)
	uassert.True(t, strings.Contains(got, `"explanation":"say \"hi\"\nnext line"`), got)
	uassert.True(t, strings.Contains(got, `"fix":"back\\slash"`), got)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "_No entries yet._"))
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Add(cross(cur), "panic|gno.land/r/x|boom | pipe", "why", "fix [link](evil)")
	list := Render("")
	uassert.True(t, strings.Contains(list, "| [1](./casebook:1) | `panic\\|gno.land/r/x\\|boom \\| pipe` | 0 |"), list)
	one := Render("1")
	uassert.True(t, strings.Contains(one, "# Case #1"), one)
	uassert.True(t, strings.Contains(one, "fix \\[link\\](evil)"), one)
	uassert.True(t, strings.Contains(Render("42"), "# Not found"))
}
