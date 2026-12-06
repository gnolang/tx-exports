package hub

import (
	"chain"
	"strconv"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/svgcard"
)

// --- GRC721 Standard Interface ---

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
	return uint64(len(editionsByOwner[owner.String()]))
}

func OwnerOf(tokenID uint64) address {
	ed, ok := editionsByID[tokenID]
	if !ok {
		panic("edition token does not exist")
	}
	return ed.Collector
}

func GetApproved(tokenID uint64) address {
	if _, ok := editionsByID[tokenID]; !ok {
		panic("edition token does not exist")
	}
	return tokenApprovals[tokenID]
}

func IsApprovedForAll(owner, operator address) bool {
	ops, ok := operatorApprovals[owner.String()]
	if !ok {
		return false
	}
	return ops[operator.String()]
}

func Approve(cur realm, to address, tokenID uint64) {
	ed, ok := editionsByID[tokenID]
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
	tokenApprovals[tokenID] = to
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
	ops, ok := operatorApprovals[caller.String()]
	if !ok {
		ops = make(map[string]bool)
		operatorApprovals[caller.String()] = ops
	}
	ops[operator.String()] = approved
	chain.Emit(
		"ApprovalForAll",
		"owner", caller.String(),
		"operator", operator.String(),
		"approved", strconv.FormatBool(approved),
	)
}

// TransferFrom transfers ownership of a collected Byline GRC721 edition to another wallet.
func TransferFrom(cur realm, from, to address, tokenID uint64) {
	ed, ok := editionsByID[tokenID]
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
		tokenApprovals[tokenID] == caller ||
		IsApprovedForAll(from, caller)
	if !isAuthorized {
		panic("caller is not owner nor approved")
	}

	// Clear single-token approval
	delete(tokenApprovals, tokenID)

	// Remove tokenID from previous owner's inventory
	removeOwnedToken(from.String(), tokenID)

	// Assign to new owner
	ed.Collector = to
	editionsByOwner[to.String()] = append(editionsByOwner[to.String()], tokenID)

	chain.Emit(
		"EditionTransferred",
		"from", from.String(),
		"to", to.String(),
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(ed.PostID, 10),
	)
}

// TokenURI returns a 100% on-chain base64 SVG data URI for the GRC721 edition.
func TokenURI(tokenID uint64) string {
	ed, ok := editionsByID[tokenID]
	if !ok {
		panic("edition token does not exist")
	}
	post, ok := postsByID[ed.PostID]
	if !ok {
		panic("parent post not found")
	}
	return svgcard.RenderEditionDataURI(svgcard.EditionCardOptions{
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

func removeOwnedToken(ownerKey string, tokenID uint64) {
	list := editionsByOwner[ownerKey]
	for i, id := range list {
		if id == tokenID {
			editionsByOwner[ownerKey] = append(list[:i], list[i+1:]...)
			return
		}
	}
}


