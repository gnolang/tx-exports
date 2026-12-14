// Package sealbox is a box of GNOT that is a standard GRC721 NFT. Whoever
// holds the token owns what is inside and can open it.
//
//   - Seal: send GNOT, get a token. The amount is recorded against it.
//   - Pass on: transfer the token like any NFT. The coins never move.
//   - Top up: anyone can add GNOT to an existing box.
//   - Open: the holder burns the token and receives everything inside.
//
// There is no admin key, no pause and no upgrade path. Tokens can only be
// burned by Open, so a token can never disappear while its box holds coins.
package sealbox

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox"
)

const (
	denom = "ugnot"
	// MinSeal is the smallest box, 0.1 GNOT, so the realm is not filled
	// with dust.
	MinSeal = int64(100000)
)

var (
	token  *grc721.Token
	nft    *grc721.PrivateLedger
	teller grc721.Teller
	boxes  *sealbox.Ledger
)

func init(cur realm) {
	token, nft = grc721.NewToken("Sealbox", "SBOX", 0, cur)
	// Frame-relative teller: acts as whoever crossed into this realm, and
	// only works inside it.
	teller = nft.CallerTeller()
	boxes = sealbox.NewLedger(MinSeal)
}

// Seal mints a box holding the GNOT attached to the call and returns its id.
// notBefore is a block height before which the box cannot be opened; 0 for
// none. note is up to 140 characters, shown on the box page.
func Seal(cur realm, note string, notBefore int64) uint64 {
	caller := cur.Previous().Address()
	amount := mustReceive(cur)
	id, err := boxes.Seal(caller, amount, note, notBefore, runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	if err := nft.Mint(caller, tid(id)); err != nil {
		panic(err)
	}
	assertSolvent(cur)
	chain.Emit("Sealed",
		"id", str(id),
		"by", caller.String(),
		"ugnot", strconv.FormatInt(amount, 10),
		"notBefore", strconv.FormatInt(notBefore, 10),
	)
	return id
}

// TopUp adds the GNOT attached to the call to box id. Anyone can top up.
func TopUp(cur realm, id uint64) {
	caller := cur.Previous().Address()
	amount := mustReceive(cur)
	newAmount, err := boxes.TopUp(id, amount)
	if err != nil {
		panic(err)
	}
	assertSolvent(cur)
	chain.Emit("ToppedUp",
		"id", str(id),
		"by", caller.String(),
		"ugnot", strconv.FormatInt(amount, 10),
		"boxUgnot", strconv.FormatInt(newAmount, 10),
	)
}

// Open burns token id and sends everything inside to the caller, who must
// be the token's current owner. An approved operator can move a box but
// cannot open it.
func Open(cur realm, id uint64) {
	caller := cur.Previous().Address()
	owner, err := token.OwnerOf(tid(id))
	if err != nil {
		panic(sealbox.ErrUnknownBox)
	}
	if owner != caller {
		panic("only the box owner can open it")
	}

	// Effects first: delete the box, lower the total, burn the token.
	amount, err := boxes.Open(id, runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	if err := nft.Burn(tid(id)); err != nil {
		panic(err)
	}

	// Payment last.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denom, amount)))
	assertSolvent(cur)
	chain.Emit("Opened", "id", str(id), "by", caller.String(), "ugnot", strconv.FormatInt(amount, 10))
}

// --- Standard GRC721 functions. Token ids are the box ids as text ("7").

func TransferFrom(cur realm, from, to address, tokenID grc721.TokenID) {
	mustBeReachable(cur, to)
	if err := teller.TransferFrom(0, cur, from, to, tokenID); err != nil {
		panic(err)
	}
}

func Approve(cur realm, to address, tokenID grc721.TokenID) {
	mustBeReachable(cur, to)
	if err := teller.Approve(0, cur, to, tokenID); err != nil {
		panic(err)
	}
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	mustBeReachable(cur, operator)
	if err := teller.SetApprovalForAll(0, cur, operator, approved); err != nil {
		panic(err)
	}
}

func OwnerOf(tokenID grc721.TokenID) address {
	owner, err := token.OwnerOf(tokenID)
	if err != nil {
		panic(err)
	}
	return owner
}

func BalanceOf(owner address) int64 {
	n, err := token.BalanceOf(owner)
	if err != nil {
		panic(err)
	}
	return n
}

func GetApproved(tokenID grc721.TokenID) address {
	addr, err := token.GetApproved(tokenID)
	if err != nil {
		panic(err)
	}
	return addr
}

func IsApprovedForAll(owner, operator address) bool {
	return token.IsApprovedForAll(owner, operator)
}

// TokenURI returns the box card as a data:image/svg+xml;base64 URI. Wallets
// such as Adena show it as the NFT's image. The full box page is at
// BoxURL.
func TokenURI(tokenID grc721.TokenID) string {
	owner, err := token.OwnerOf(tokenID)
	if err != nil {
		panic(err)
	}
	id, err := strconv.ParseUint(tokenID.String(), 10, 64)
	if err != nil {
		panic(sealbox.ErrUnknownBox)
	}
	b, ok := boxes.Get(id)
	if !ok {
		panic(sealbox.ErrUnknownBox)
	}
	return cardDataURI(b, owner, runtime.ChainHeight())
}

// BoxURL returns the gnoweb path of a box's page.
func BoxURL(tokenID grc721.TokenID) string {
	if _, err := token.OwnerOf(tokenID); err != nil {
		panic(err)
	}
	return realmURL + ":box/" + tokenID.String()
}

func Name() string       { return token.GetName() }
func Symbol() string     { return token.GetSymbol() }
func TotalSupply() int64 { return token.TotalSupply() }

// --- Reads.

// Contents returns the ugnot inside box id; ok is false once it is opened.
func Contents(id uint64) (ugnot int64, ok bool) {
	b, ok := boxes.Get(id)
	return b.Amount, ok
}

// Info returns a copy of box id.
func Info(id uint64) (sealbox.Box, bool) { return boxes.Get(id) }

// Total returns the ugnot held across all unopened boxes.
func Total() int64 { return boxes.Total() }

// mustReceive returns the ugnot attached to a direct user call.
func mustReceive(cur realm) int64 {
	// These checks are a pair: only for a direct user call do the coins in
	// OriginSend() reliably land at this realm. A `maketx run` script or
	// another realm could spend the envelope before calling us.
	if !cur.Previous().IsUserCall() {
		panic("coins must be sent by a direct user call (maketx call)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("attach a positive amount of ugnot and no other coin")
	}
	return sent[0].Amount
}

// assertSolvent aborts if the realm holds less than its boxes promise.
func assertSolvent(cur realm) {
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), denom) < boxes.Total() {
		panic("invariant broken: balance below boxed total")
	}
}

// mustBeReachable refuses addresses that could never act on a box, which
// would lock its coins for good:
//   - an all-capitals address: bech32 accepts it, but callers always
//     arrive in lowercase, so the holder could never match it;
//   - this realm itself, which has no way to open or move a box.
func mustBeReachable(cur realm, a address) {
	if string(a) != strings.ToLower(string(a)) {
		panic("address must be lowercase")
	}
	if a == cur.Address() {
		panic("cannot send a box to the Sealbox realm")
	}
}

func tid(id uint64) grc721.TokenID { return grc721.TokenID(str(id)) }

func str(id uint64) string { return strconv.FormatUint(id, 10) }
