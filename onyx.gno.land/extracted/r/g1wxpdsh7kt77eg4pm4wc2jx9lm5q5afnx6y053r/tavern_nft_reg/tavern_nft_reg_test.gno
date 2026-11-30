package tavern_nft_reg

import (
	"testing"

	"chain"

	"gno.land/p/nt/grc721/metadata/v0"
	"gno.land/p/nt/grc721/royalty/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// newTestCollection creates a GRC721 token with metadata + royalty
// extensions and registers it, returning its registry key and the
// private ledger (so tests can mint directly).
func newTestCollection(cur realm, symbol string) (string, *grc721.Token, *grc721.PrivateLedger) {
	var tok *grc721.Token
	var led *grc721.PrivateLedger
	func(cur realm) {
		tok, led = grc721.NewToken("Test Friends", symbol, 0, cur)
	}(cross(cur))
	meta, _ := metadata.NewMetadata(led)
	roy, _ := royalty.NewRoyalty(led, 1000)
	key := Register(cross(cur), tok, meta, roy, "")
	return key, tok, led
}

func regAddr() address {
	return chain.PackageAddress("gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/tavern_nft_reg")
}

func TestRegisterAndGet(cur realm, t *testing.T) {
	key, tok, _ := newTestCollection(cur, "RG1")
	uassert.True(t, Has(key), "collection must be registered")
	uassert.True(t, Get(key) == tok, "registry must return the same token")
	uassert.True(t, MustGet(key) == tok, "MustGet must return the same token")
	uassert.Equal(t, key, "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/tavern_nft_reg.RG1")
	uassert.True(t, GetMetadata(key) != nil, "metadata view must resolve")
	uassert.True(t, GetRoyalty(key) != nil, "royalty view must resolve")
	uassert.True(t, Get("gno.land/r/nope.NOPE") == nil, "unknown key must return nil")
}

func TestRegisterTwicePanics(cur realm, t *testing.T) {
	var tok *grc721.Token
	var led *grc721.PrivateLedger
	func(cur realm) {
		tok, led = grc721.NewToken("Test Friends", "RG2", 0, cur)
	}(cross(cur))
	meta, _ := metadata.NewMetadata(led)
	roy, _ := royalty.NewRoyalty(led, 1000)
	Register(cross(cur), tok, meta, roy, "")
	uassert.AbortsWithMessage(t, cur, "tavern_nft_reg: collection already registered", func() {
		Register(cross(cur), tok, meta, roy, "")
	})
}

func TestTransferFrom(cur realm, t *testing.T) {
	key, tok, led := newTestCollection(cur, "RG3")
	alice := testutils.TestAddress("reg-alice")
	bob := testutils.TestAddress("reg-bob")
	checkErr(led.Mint(alice, "1"))
	// Alice approves this registry realm (acting as the marketplace).
	checkErr(led.Approve(alice, regAddr(), "1"))
	// Non-crossing call, forwarding the test's own cur: the actor is
	// this realm's address, which Alice approved.
	checkErr(TransferFrom(0, cur, key, alice, bob, "1"))
	owner, err := tok.OwnerOf("1")
	checkErr(err)
	uassert.Equal(t, bob, owner)
}

func TestTransferFromWithoutApproval(cur realm, t *testing.T) {
	key, _, led := newTestCollection(cur, "RG4")
	alice := testutils.TestAddress("reg-alice2")
	bob := testutils.TestAddress("reg-bob2")
	checkErr(led.Mint(alice, "1"))
	// No approval: the transfer must fail.
	err := TransferFrom(0, cur, key, alice, bob, "1")
	uassert.True(t, err != nil, "transfer without approval must fail")
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
