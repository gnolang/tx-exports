package admitone

import (
	"gno.land/p/nt/grc721/v0"
)

// Tickets are GRC721 tokens, and a GRC721 ledger moves a token for its owner
// or for anyone the owner approved. A ticket that could move that way would
// walk around the resale desk: past the price cap, the minute a listing waits
// and the limit of tickets per address. Two things keep the ledger shut.
//
// Nothing outside this realm is handed a way to write to it: Token returns
// readOnly, which answers GRC721's questions itself and does not carry the
// ledger's token. (A teller of the grc721 package embeds the token, and
// through it a caller can make a teller of its own that writes.)
//
// And the ledger refuses a transfer anyway unless the desk is in the middle
// of a sale: deskOnly is attached to it and runs on every movement, so the
// rule does not rest on nobody ever holding a teller. The ledger has written
// the move by the time it asks, and deskOnly answers with a panic: a caller in
// another realm cannot catch it, so the transaction ends there and the move is
// undone with it. Nothing in this realm catches panics.

// atDesk is true only while BuyListed hands a ticket to its buyer.
var atDesk bool

// handOver moves a listed ticket from its seller to its buyer.
func handOver(t *ticket, seller, buyer address) {
	atDesk = true
	err := ledger.TransferFrom(seller, seller, buyer, grc721.TokenID(t.id))
	atDesk = false
	if err != nil {
		panic(err)
	}
}

type deskOnly struct{}

func (deskOnly) ExtensionKind() string { return "admitone/desk-only" }

func (deskOnly) OnMint(_ address, _ grc721.TokenID) {}

func (deskOnly) OnBurn(_ grc721.TokenID) {}

func (deskOnly) OnTransfer(_, _ address, _ grc721.TokenID) {
	if !atDesk {
		panic("tickets change hands only at the resale desk")
	}
}

// readOnly is the view of the ledger that Token returns.
type readOnly struct{}

var _ grc721.Teller = readOnly{}

func (readOnly) GetName() string    { return nft.GetName() }
func (readOnly) GetSymbol() string  { return nft.GetSymbol() }
func (readOnly) ID() string         { return nft.ID() }
func (readOnly) TotalSupply() int64 { return nft.TotalSupply() }

func (readOnly) BalanceOf(owner address) (int64, error) { return nft.BalanceOf(owner) }

func (readOnly) OwnerOf(tid grc721.TokenID) (address, error) { return nft.OwnerOf(tid) }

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
