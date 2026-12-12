package stampback

import (
	"chain"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// One hour of blocks: testing.SkipHeights advances the clock 5 s per block.
const hour = 720

func TestPostThenPickUp(cur realm, t *testing.T) {
	alice, bob := testutils.TestAddress("pp-alice"), testutils.TestAddress("pp-bob")
	posted0, picked0, _, _ := Totals()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), bob, "hello bob", 72)

	c, ok := Get(bob, id)
	uassert.True(t, ok)
	uassert.Equal(t, string(alice), c.From)
	uassert.False(t, c.ByRealm)
	uassert.Equal(t, "hello bob", c.Text)
	uassert.Equal(t, int64(72*3600), c.Expires-c.Posted)
	uassert.Equal(t, 1, Waiting(bob))

	testing.SetRealm(testing.NewUserRealm(bob))
	PickUp(cross(cur), id)

	_, ok = Get(bob, id)
	uassert.False(t, ok)
	uassert.Equal(t, 0, Waiting(bob))
	posted1, picked1, _, _ := Totals()
	uassert.Equal(t, posted0+1, posted1)
	uassert.Equal(t, picked0+1, picked1)

	// A postcard can be picked up only once.
	uassert.AbortsContains(t, cur, "is waiting for you", func() { PickUp(cross(cur), id) })
}

func TestOnlyTheAddresseeCanPickUp(cur realm, t *testing.T) {
	alice, bob, mallory := testutils.TestAddress("oa-alice"), testutils.TestAddress("oa-bob"), testutils.TestAddress("oa-mallory")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), bob, "for bob only", 1)

	// The inbox is the caller's own: neither a stranger nor the sender can
	// even name bob's postcard, before or after it expires.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "is waiting for you", func() { PickUp(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "is waiting for you", func() { PickUp(cross(cur), id) })
	testing.SkipHeights(2 * hour)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "is waiting for you", func() { PickUp(cross(cur), id) })

	// The addressee still can, even after expiry.
	testing.SetRealm(testing.NewUserRealm(bob))
	PickUp(cross(cur), id)
}

func TestCallsThroughRealmsAndScriptsAreRejected(cur realm, t *testing.T) {
	alice, bob := testutils.TestAddress("cr-alice"), testutils.TestAddress("cr-bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), bob, "hi", 1)
	testing.SkipHeights(30 * hour)

	const notDirect = "must be called directly by an account"
	callers := []runtime.Realm{
		// another realm's code, e.g. a wrapper that would collect the refund
		testing.NewCodeRealm("gno.land/r/test/wrapper"),
		// a `gnokey maketx run` script signed by the addressee or the sender
		runtime.NewRealm(bob, "gno.land/e/"+string(bob)+"/run"),
		runtime.NewRealm(alice, "gno.land/e/"+string(alice)+"/run"),
	}
	for _, caller := range callers {
		testing.SetRealm(caller)
		uassert.AbortsContains(t, cur, notDirect, func() { Post(cross(cur), bob, "x", 1) }, caller.PkgPath())
		uassert.AbortsContains(t, cur, notDirect, func() { PickUp(cross(cur), id) }, caller.PkgPath())
		uassert.AbortsContains(t, cur, notDirect, func() { Reclaim(cross(cur), bob, id) }, caller.PkgPath())
		uassert.AbortsContains(t, cur, notDirect, func() { Sweep(cross(cur), bob, id) }, caller.PkgPath())
	}

	// Notify is the other way round: realms only.
	for _, caller := range []runtime.Realm{
		testing.NewUserRealm(alice),
		runtime.NewRealm(alice, "gno.land/e/"+string(alice)+"/run"),
	} {
		testing.SetRealm(caller)
		uassert.AbortsContains(t, cur, "only another realm's code may call Notify", func() { Notify(cross(cur), bob, "x", 1) })
	}
	uassert.Equal(t, 1, Waiting(bob))
}

// Identity comes only from cur.Previous(). The transaction's origin caller
// is never consulted, so a relay realm gains nothing from being reached in a
// transaction the addressee or the sender signed. Coins attached to a call
// are never read, so they lift no limit.
func TestOriginCallerAndAttachedCoinsGrantNothing(cur realm, t *testing.T) {
	alice, bob := testutils.TestAddress("oc-alice"), testutils.TestAddress("oc-bob")
	const relay = "gno.land/r/test/relay"
	const notDirect = "must be called directly by an account"
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), bob, "for bob", 72)

	// bob signed the transaction, but the call reaches Stampback through a
	// relay realm. The caller Stampback sees is the relay, not bob, and the
	// signer is visible only through chain/runtime/unsafe, which it does not
	// import. It refuses rather than guess.
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewCodeRealm(relay))
	uassert.AbortsContains(t, cur, notDirect, func() { PickUp(cross(cur), id) })

	// alice signed, and a relay tries to post in her name.
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm(relay))
	uassert.AbortsContains(t, cur, notDirect, func() { Post(cross(cur), bob, "not from alice", 72) })

	// Attached coins buy no ninth postcard.
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 1; i < SenderCap; i++ {
		Post(cross(cur), bob, "again", 72)
	}
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000_000)})
	uassert.AbortsContains(t, cur, "you already have 8 postcards waiting", func() { Post(cross(cur), bob, "paid extra", 72) })
	testing.SetOriginSend(nil)
	uassert.Equal(t, SenderCap, Waiting(bob))

	testing.SetRealm(testing.NewUserRealm(bob))
	PickUp(cross(cur), id)
	uassert.Equal(t, SenderCap-1, Waiting(bob))
}

func TestNotify(cur realm, t *testing.T) {
	bob, sweeper := testutils.TestAddress("nt-bob"), testutils.TestAddress("nt-sweeper")
	const shop = "gno.land/r/test/shop"
	testing.SetRealm(testing.NewCodeRealm(shop))
	id := Notify(cross(cur), bob, "Your order shipped.", 1)

	c, ok := Get(bob, id)
	uassert.True(t, ok)
	uassert.True(t, c.ByRealm)
	uassert.Equal(t, shop, c.From)

	// A realm cannot write to its own address.
	uassert.AbortsContains(t, cur, "its own address", func() { Notify(cross(cur), chain.PackageAddress(shop), "x", 1) })

	// Nobody can reclaim it, not even after expiry: not the shop (it is not
	// an account) and not an account (it did not post it).
	testing.SkipHeights(2 * hour)
	testing.SetRealm(testing.NewUserRealm(sweeper))
	uassert.AbortsContains(t, cur, "left by a realm cannot be reclaimed", func() { Reclaim(cross(cur), bob, id) })
	uassert.AbortsContains(t, cur, "can be swept from", func() { Sweep(cross(cur), bob, id) })

	// Once expired for the grace period, anyone may sweep it.
	testing.SkipHeights(GraceHours * hour)
	Sweep(cross(cur), bob, id)
	_, ok = Get(bob, id)
	uassert.False(t, ok)
}

func TestReclaim(cur realm, t *testing.T) {
	alice, bob, mallory := testutils.TestAddress("rc-alice"), testutils.TestAddress("rc-bob"), testutils.TestAddress("rc-mallory")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), bob, "if you don't come for it, I'll take it back", 1)

	uassert.AbortsContains(t, cur, "has not expired", func() { Reclaim(cross(cur), bob, id) })
	testing.SkipHeights(hour)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "only the account that posted", func() { Reclaim(cross(cur), bob, id) })
	uassert.AbortsContains(t, cur, "can be swept from", func() { Sweep(cross(cur), bob, id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	Reclaim(cross(cur), bob, id)
	_, ok := Get(bob, id)
	uassert.False(t, ok)
	uassert.AbortsContains(t, cur, "no such postcard", func() { Reclaim(cross(cur), bob, id) })
}

func TestSweep(cur realm, t *testing.T) {
	alice, bob, dave := testutils.TestAddress("sw-alice"), testutils.TestAddress("sw-bob"), testutils.TestAddress("sw-dave")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), bob, "nobody came", 1)

	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsContains(t, cur, "can be swept from", func() { Sweep(cross(cur), bob, id) })
	testing.SkipHeights((1 + GraceHours) * hour)
	_, _, _, swept0 := Totals()
	Sweep(cross(cur), bob, id)
	_, _, _, swept1 := Totals()
	uassert.Equal(t, swept0+1, swept1)
	uassert.AbortsContains(t, cur, "no such postcard", func() { Sweep(cross(cur), bob, id) })
}

func TestPostLimits(cur realm, t *testing.T) {
	alice, bob := testutils.TestAddress("pl-alice"), testutils.TestAddress("pl-bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	long := strings.Repeat("a", MaxTextBytes+1)
	cases := []struct {
		to   address
		text string
		ttl  int
		want string
	}{
		{bob, "", 1, "1 to 280 bytes"},
		{bob, long, 1, "1 to 280 bytes"},
		{bob, " \n\t ", 1, "not only spaces"},
		{bob, "bad \xff byte", 1, "readable UTF-8"},
		{bob, "hi", 0, "ttlHours must be 1 to 720"},
		{bob, "hi", MaxTTLHours + 1, "ttlHours must be 1 to 720"},
		{address("g1notanaddress"), "hi", 1, "not a valid address"},
		{alice, "hi", 1, "to yourself"},
		{chain.PackageAddress(realmPath), "hi", 1, "own address"},
	}
	for _, tc := range cases {
		uassert.AbortsContains(t, cur, tc.want, func() { Post(cross(cur), tc.to, tc.text, tc.ttl) }, tc.want)
	}
	// The limits themselves are allowed.
	Post(cross(cur), bob, strings.Repeat("é", MaxTextBytes/2), MaxTTLHours)
	Post(cross(cur), bob, "x", MinTTLHours)
}

func TestInboxCaps(cur realm, t *testing.T) {
	bob := testutils.TestAddress("ic-bob")
	senders := make([]address, InboxCap/SenderCap+1)
	for i := range senders {
		senders[i] = testutils.TestAddress("ic-sender-" + string(rune('a'+i)))
	}

	// One sender can have at most SenderCap postcards waiting in one inbox.
	testing.SetRealm(testing.NewUserRealm(senders[0]))
	for i := 0; i < SenderCap; i++ {
		Post(cross(cur), bob, "spam", 1)
	}
	uassert.AbortsContains(t, cur, "you already have 8 postcards waiting", func() { Post(cross(cur), bob, "spam", 1) })

	// Fill the inbox from several senders.
	for s := 1; s < InboxCap/SenderCap; s++ {
		testing.SetRealm(testing.NewUserRealm(senders[s]))
		for i := 0; i < SenderCap; i++ {
			Post(cross(cur), bob, "spam", 1)
		}
	}
	uassert.Equal(t, InboxCap, Waiting(bob))
	testing.SetRealm(testing.NewUserRealm(senders[len(senders)-1]))
	uassert.AbortsContains(t, cur, "already has 64 postcards waiting", func() { Post(cross(cur), bob, "one more", 1) })

	// The addressee clears one (and collects its stamp); the inbox opens again.
	testing.SetRealm(testing.NewUserRealm(bob))
	start, end := inboxRange(bob)
	var first uint64
	cards.Iterate(start, end, func(k string, v any) bool {
		first = decode(k, v.(string)).id
		return true
	})
	PickUp(cross(cur), first)
	testing.SetRealm(testing.NewUserRealm(senders[len(senders)-1]))
	Post(cross(cur), bob, "now it fits", 1)
	uassert.Equal(t, InboxCap, Waiting(bob))
}

func TestRecordRoundTrip(t *testing.T) {
	to := testutils.TestAddress("rt-to")
	text := "pipes | stay | in the text\nand newlines too"
	c := decode(keyOf(to, 42), encode(byRealm, "gno.land/r/x/y", 1700000000, 1700003600, text))
	uassert.Equal(t, uint64(42), c.id)
	uassert.Equal(t, string(to), string(c.to))
	uassert.Equal(t, "gno.land/r/x/y", c.from)
	uassert.Equal(t, int64(1700000000), c.posted)
	uassert.Equal(t, int64(1700003600), c.expires)
	uassert.Equal(t, text, c.text)
	rec := encode(byRealm, "gno.land/r/x/y", 1, 2, "t")
	uassert.True(t, sentBy(rec, "gno.land/r/x/y"))
	uassert.False(t, sentBy(rec, "gno.land/r/x"))
	uassert.False(t, sentBy(rec, "gno.land/r/x/yz"))
	uassert.False(t, sentBy("a|", "g1"))
	uassert.Equal(t, string(to)+"/0000000042", keyOf(to, 42))
}
