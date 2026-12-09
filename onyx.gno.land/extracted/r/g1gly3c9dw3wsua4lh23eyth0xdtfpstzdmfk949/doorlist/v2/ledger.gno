package doorlist

import (
	"gno.land/p/nt/grc721/v0"
)

// Tickets are GRC721 tokens, so wallets and other realms can see who holds
// what. A GRC721 ledger would also let an owner hand a token to anyone, and a
// ticket that moved that way would walk around the resale desk: past the
// price cap, the minute a listing waits, and the tickets-per-address limit.
// Two things keep the ledger shut:
//
//   - Token returns readOnly, which answers GRC721's questions itself and
//     carries no way to write;
//   - deskOnly is registered on the ledger and runs on every transfer; it
//     panics unless BuyListed is handing a ticket over. The panic undoes the
//     whole transaction, and nothing in this realm recovers from panics.
//
// Minting and burning go through this realm's own functions only.

var (
	nft    *grc721.Token
	ledger *grc721.PrivateLedger

	atDesk bool // true only while BuyListed moves a ticket
)

func init(cur realm) {
	nft, ledger = grc721.NewToken("Doorlist tickets", "DOOR", 0, cur)
	ledger.RegisterExtension(deskOnly{})
}

// handOver moves a listed ticket from its seller to its buyer.
func handOver(t *Ticket, seller, buyer address) {
	atDesk = true
	err := ledger.TransferFrom(seller, seller, buyer, grc721.TokenID(t.ID))
	atDesk = false
	if err != nil {
		panic(err.Error())
	}
}

func mint(t *Ticket) {
	if err := ledger.Mint(t.Holder, grc721.TokenID(t.ID)); err != nil {
		panic(err.Error())
	}
}

func burn(t *Ticket) {
	if err := ledger.Burn(grc721.TokenID(t.ID)); err != nil {
		panic(err.Error())
	}
}

type deskOnly struct{}

func (deskOnly) ExtensionKind() string              { return "doorlist/desk-only" }
func (deskOnly) OnMint(_ address, _ grc721.TokenID) {}
func (deskOnly) OnBurn(_ grc721.TokenID)            {}
func (deskOnly) OnTransfer(_, _ address, _ grc721.TokenID) {
	if !atDesk {
		panic("tickets change hands only at the resale desk")
	}
}

// Token is a read-only GRC721 view of every ticket: it answers OwnerOf,
// BalanceOf and the rest, and refuses writes.
func Token() grc721.Teller { return readOnly{} }

type readOnly struct{}

var _ grc721.Teller = readOnly{}

func (readOnly) GetName() string                                 { return nft.GetName() }
func (readOnly) GetSymbol() string                               { return nft.GetSymbol() }
func (readOnly) ID() string                                      { return nft.ID() }
func (readOnly) TotalSupply() int64                              { return nft.TotalSupply() }
func (readOnly) BalanceOf(owner address) (int64, error)          { return nft.BalanceOf(owner) }
func (readOnly) OwnerOf(tid grc721.TokenID) (address, error)     { return nft.OwnerOf(tid) }
func (readOnly) GetApproved(tid grc721.TokenID) (address, error) { return nft.GetApproved(tid) }
func (readOnly) IsApprovedForAll(owner, operator address) bool {
	return nft.IsApprovedForAll(owner, operator)
}

func (readOnly) Approve(_ int, _ realm, _ address, _ grc721.TokenID) error {
	return grc721.ErrReadonly
}

func (readOnly) SetApprovalForAll(_ int, _ realm, _ address, _ bool) error {
	return grc721.ErrReadonly
}

func (readOnly) TransferFrom(_ int, _ realm, _, _ address, _ grc721.TokenID) error {
	return grc721.ErrReadonly
}
