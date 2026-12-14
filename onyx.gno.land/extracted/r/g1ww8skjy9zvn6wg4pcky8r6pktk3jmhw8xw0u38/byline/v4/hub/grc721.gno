package hub

import (
	"chain"
	"strconv"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/svgcard"
)

// --- GRC721 Standard Interface (uint64 + strict string TokenID entrypoints) ---

func Name() string {
	return "Byline Editions"
}

func Symbol() string {
	return "BYLINE"
}

func BalanceOf(owner address) uint64 {
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	return ownerEditionCount(owner.String())
}

func OwnerOf(tokenID uint64) address {
	ed, ok := getEdition(tokenID)
	if !ok {
		panic("edition token does not exist")
	}
	return ed.Collector
}

func TokenOwnerOf(tokenID string) address {
	return OwnerOf(parseTokenIDStr(tokenID))
}

func GetApproved(tokenID uint64) address {
	if _, ok := getEdition(tokenID); !ok {
		panic("edition token does not exist")
	}
	return getTokenApproval(tokenID)
}

func TokenApproved(tokenID string) address {
	return GetApproved(parseTokenIDStr(tokenID))
}

func IsApprovedForAll(owner, operator address) bool {
	return getOperatorApproved(owner, operator)
}

func Approve(cur realm, to address, tokenID uint64) {
	approveToken(cur, to, tokenID)
}

func ApproveToken(cur realm, to address, tokenID string) {
	approveToken(cur, to, parseTokenIDStr(tokenID))
}

func approveToken(cur realm, to address, tokenID uint64) {
	ed, ok := getEdition(tokenID)
	if !ok {
		panic("edition token does not exist")
	}
	caller := cur.Previous().Address()
	if caller != ed.Collector && !IsApprovedForAll(ed.Collector, caller) {
		panic("caller is not token owner nor approved operator")
	}
	if to == ed.Collector {
		panic("cannot approve current owner")
	}
	setTokenApproval(tokenID, to)
	chain.Emit(
		"Approval",
		"owner", ed.Collector.String(),
		"approved", to.String(),
		"tokenId", strconv.FormatUint(tokenID, 10),
	)
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	caller := cur.Previous().Address()
	if !operator.IsValid() {
		panic("invalid operator address")
	}
	if operator == caller {
		panic("cannot approve self as operator")
	}
	setOperatorApproved(caller, operator, approved)
	chain.Emit(
		"ApprovalForAll",
		"owner", caller.String(),
		"operator", operator.String(),
		"approved", strconv.FormatBool(approved),
	)
}

// TransferFrom transfers ownership of a collected Byline GRC721 edition in O(log N) AVL time.
func TransferFrom(cur realm, from, to address, tokenID uint64) {
	transferTokenFrom(cur, from, to, tokenID)
}

func TransferTokenFrom(cur realm, from, to address, tokenID string) {
	transferTokenFrom(cur, from, to, parseTokenIDStr(tokenID))
}

func SafeTransferFrom(cur realm, from, to address, tokenID string) {
	transferTokenFrom(cur, from, to, parseTokenIDStr(tokenID))
}

func transferTokenFrom(cur realm, from, to address, tokenID uint64) {
	ed, ok := getEdition(tokenID)
	if !ok {
		panic("edition token does not exist")
	}
	if !to.IsValid() {
		panic("invalid recipient address")
	}
	if ed.Collector != from {
		panic("from address is not token owner")
	}
	if from == to {
		panic("cannot transfer to current owner")
	}
	caller := cur.Previous().Address()
	isAuthorized := caller == from ||
		getTokenApproval(tokenID) == caller ||
		IsApprovedForAll(from, caller)
	if !isAuthorized {
		panic("caller is not owner nor approved")
	}

	delTokenApproval(tokenID)
	removeOwnedToken(from.String(), tokenID, ed.PostID)

	ed.Collector = to
	setEdition(ed)
	addOwnedToken(to.String(), tokenID, ed.PostID)

	chain.Emit(
		"EditionTransferred",
		"from", from.String(),
		"to", to.String(),
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(ed.PostID, 10),
	)
}

// BurnEdition permanently destroys an edition owned by caller (or approved operator),
// removing all AVL index entries to reclaim Gno storage deposit.
func BurnEdition(cur realm, tokenID uint64) {
	ed, ok := getEdition(tokenID)
	if !ok {
		panic("edition token does not exist")
	}
	caller := cur.Previous().Address()
	isAuthorized := caller == ed.Collector ||
		getTokenApproval(tokenID) == caller ||
		IsApprovedForAll(ed.Collector, caller)
	if !isAuthorized {
		panic("caller is not owner nor approved")
	}

	owner := ed.Collector
	delTokenApproval(tokenID)
	removeOwnedToken(owner.String(), tokenID, ed.PostID)
	deleteEdition(tokenID)

	chain.Emit(
		"EditionBurned",
		"owner", owner.String(),
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(ed.PostID, 10),
	)
}

// TokenURI returns a standard GRC721 JSON metadata URI ("data:application/json;base64,...")
// containing the embedded on-chain Swiss SVG data URI in its "image" field.
func TokenURI(tokenID uint64) string {
	ed, ok := getEdition(tokenID)
	if !ok {
		panic("edition token does not exist")
	}
	post, ok := getPost(ed.PostID)
	if !ok {
		panic("parent post not found")
	}
	return svgcard.RenderEditionMetadataURI(svgcard.EditionCardOptions{
		TokenID:       ed.TokenID,
		Title:         post.Title,
		AuthorHandle:  post.AuthorHandle,
		Slug:          post.Slug,
		Serial:        ed.Serial,
		MaxSupply:     post.MaxSupply,
		PriceUgnot:    ed.PaidUgnot,
		CollectorAddr: ed.Collector.String(),
		BlockHeight:   ed.MintedHeight,
		ContentHash:   ed.ContentHash,
	})
}

func TokenURIOf(tokenID string) string {
	return TokenURI(parseTokenIDStr(tokenID))
}
