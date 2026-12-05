package nftmarketplace_02

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	gnotDenom             = "ugnot"
	mintPrice             = int64(1000000)
	maxNameLength         = 80
	maxDescriptionLength  = 500
	maxURILength          = 2048
	maxCollectionNameLength = 80
	maxCollectionDescriptionLength = 500
)

var (
	nfts              []*NFT
	nextNFTID         = 1
	collections       []*Collection
	nextCollectionID  = 1
	admin             address
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

func MintNFT(cur realm, name, description, imageURI, metadataURI string) {
	runtime.AssertOriginCall()
	if !validNFTInput(name, description, imageURI, metadataURI) {
		panic("invalid NFT metadata")
	}
	owner := requireExactPayment(cur, mintPrice)

	nft := &NFT{
		ID:          nextNFTID,
		Name:        name,
		Description: description,
		ImageURI:    imageURI,
		MetadataURI: metadataURI,
		Creator:     owner,
		Owner:       owner,
	}
	nfts = append(nfts, nft)
	nextNFTID++

	sendRealmCoins(cur, admin, mintPrice)
}

func MintNFTInCollection(cur realm, collectionID, name, description, imageURI, metadataURI string) {
	runtime.AssertOriginCall()
	if !validNFTInput(name, description, imageURI, metadataURI) {
		panic("invalid NFT metadata")
	}
	owner := requireExactPayment(cur, mintPrice)

	collection := findCollection(collectionID)
	if collection == nil {
		panic("collection not found")
	}
	if collection.Creator != owner {
		panic("only the collection creator can mint into this collection")
	}

	nft := &NFT{
		ID:           nextNFTID,
		CollectionID: collectionID,
		Name:         name,
		Description:  description,
		ImageURI:     imageURI,
		MetadataURI:  metadataURI,
		Creator:      owner,
		Owner:        owner,
	}
	nfts = append(nfts, nft)
	nextNFTID++
	collection.NFTCount++

	sendRealmCoins(cur, admin, mintPrice)
}

func CreateCollection(cur realm, name, description string) {
	runtime.AssertOriginCall()
	creator := requireDirectUser(cur)
	if strings.TrimSpace(name) == "" || len(name) > maxCollectionNameLength {
		panic("invalid collection name")
	}
	if len(description) > maxCollectionDescriptionLength {
		panic("collection description too long")
	}
	if hasUnsupportedControlChars(name) || hasUnsupportedControlChars(description) {
		panic("collection metadata contains unsupported control characters")
	}

	id := strconv.Itoa(nextCollectionID)
	collections = append(collections, &Collection{
		ID:          id,
		Name:        name,
		Description: description,
		Creator:     creator,
		NFTCount:    0,
	})
	nextCollectionID++
}

func Approve(cur realm, to address, collectionID string, tokenID int) {
	runtime.AssertOriginCall()
	owner := requireDirectUser(cur)
	nft := findNFTByCollectionAndID(collectionID, tokenID)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != owner {
		panic("only the owner can approve this NFT")
	}
	if nft.Listed {
		panic("cancel the listing before approving this NFT")
	}
	if !to.IsValid() || to == owner {
		panic("invalid recipient address")
	}

	nft.Approved = to
}

func TransferFrom(cur realm, from, to address, collectionID string, tokenID int) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	nft := findNFTByCollectionAndID(collectionID, tokenID)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != from {
		panic("sender is not the owner of this NFT")
	}
	if caller != from && caller != nft.Approved && caller != admin {
		panic("caller is not authorized to transfer this NFT")
	}
	if !to.IsValid() || to == from {
		panic("invalid recipient address")
	}

	nft.Approved = address{}
	nft.Owner = to
}

func TransferNFT(cur realm, id int, recipient address) {
	runtime.AssertOriginCall()
	owner := requireDirectUser(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != owner {
		panic("only the owner can transfer this NFT")
	}
	if nft.Listed {
		panic("cancel the listing before transferring this NFT")
	}
	if !recipient.IsValid() || recipient == owner {
		panic("invalid recipient address")
	}

	nft.Owner = recipient
}

func ListNFT(cur realm, id int, price int64) {
	runtime.AssertOriginCall()
	owner := requireNoPayment(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != owner {
		panic("only the owner can list this NFT")
	}
	if nft.Listed {
		panic("NFT is already listed")
	}
	if price <= 0 {
		panic("listing price must be greater than zero")
	}

	nft.Listed = true
	nft.ListingPrice = price
}

func CancelListing(cur realm, id int) {
	runtime.AssertOriginCall()
	owner := requireNoPayment(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != owner {
		panic("only the owner can cancel this listing")
	}
	if !nft.Listed {
		panic("NFT is not listed")
	}

	nft.Listed = false
	nft.ListingPrice = 0
}

func BuyNFT(cur realm, id int) {
	runtime.AssertOriginCall()
	buyer := requireDirectUser(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if !nft.Listed {
		panic("NFT is not listed")
	}
	if nft.Owner == buyer {
		panic("owner cannot buy their own NFT")
	}
	requirePayment(nft.ListingPrice)

	seller := nft.Owner
	sendRealmCoins(cur, seller, nft.ListingPrice)
	nft.Owner = buyer
	nft.Listed = false
	nft.ListingPrice = 0
}

func GetMintPriceUGNOT() int64 {
	return mintPrice
}

func GetRealmAddress(cur realm) string {
	return cur.Address().String()
}

func OwnerOf(collectionID string, tokenID int) string {
	nft := findNFTByCollectionAndID(collectionID, tokenID)
	if nft == nil {
		return ""
	}
	return nft.Owner.String()
}

func IsApproved(cur realm, collectionID string, tokenID int, caller address) bool {
	nft := findNFTByCollectionAndID(collectionID, tokenID)
	if nft == nil {
		return false
	}
	if nft.Owner == caller {
		return true
	}
	if nft.Approved == caller {
		return true
	}
	return false
}

func GetNFTsJSON() string {
	output := "["
	for i, nft := range nfts {
		if i > 0 {
			output += ","
		}
		output += nft.JSON()
	}
	return output + "]"
}

func GetCollectionsJSON() string {
	output := "["
	for i, c := range collections {
		if i > 0 {
			output += ","
		}
		output += c.JSON()
	}
	return output + "]"
}

func GetNFTsByCollectionJSON(collectionID string) string {
	output := "["
	first := true
	for _, nft := range nfts {
		if nft.CollectionID != collectionID {
			continue
		}
		if !first {
			output += ","
		}
		output += nft.JSON()
		first = false
	}
	return output + "]"
}

func validNFTInput(name, description, imageURI, metadataURI string) bool {
	if strings.TrimSpace(name) == "" || len(name) > maxNameLength {
		return false
	}
	if len(description) > maxDescriptionLength {
		return false
	}
	if !validURI(imageURI) || !validURI(metadataURI) {
		return false
	}
	return !hasUnsupportedControlChars(name) &&
		!hasUnsupportedControlChars(description) &&
		!hasUnsupportedControlChars(imageURI) &&
		!hasUnsupportedControlChars(metadataURI)
}

func validURI(uri string) bool {
	if len(uri) == 0 || len(uri) > maxURILength {
		return false
	}
	return strings.HasPrefix(uri, "https://") || strings.HasPrefix(uri, "ipfs://")
}

func hasUnsupportedControlChars(value string) bool {
	for _, char := range value {
		if char < 32 && char != '\n' && char != '\r' && char != '\t' {
			return true
		}
	}
	return false
}

func findNFT(id int) *NFT {
	for _, nft := range nfts {
		if nft.ID == id {
			return nft
		}
	}
	return nil
}

func findNFTByCollectionAndID(collectionID string, tokenID int) *NFT {
	for _, nft := range nfts {
		if nft.CollectionID == collectionID && nft.ID == tokenID {
			return nft
		}
	}
	return nil
}

func findCollection(id string) *Collection {
	for _, c := range collections {
		if c.ID == id {
			return c
		}
	}
	return nil
}

func requireDirectUser(cur realm) address {
	caller := cur.Previous()
	if !unsafe.PreviousRealm().IsUserCall() {
		panic("only a direct user transaction is allowed")
	}
	return caller.Address()
}

func requireNoPayment(cur realm) address {
	owner := requireDirectUser(cur)
	if !unsafe.OriginSend().IsZero() {
		panic("this action does not accept a payment")
	}
	return owner
}

func requireExactPayment(cur realm, amount int64) address {
	owner := requireDirectUser(cur)
	requirePayment(amount)
	return owner
}

func requirePayment(amount int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(gnotDenom) != amount {
		panic("incorrect GNOT payment")
	}
}

func sendRealmCoins(cur realm, recipient address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		recipient,
		chain.NewCoins(chain.NewCoin(gnotDenom, amount)),
	)
}

func (n NFT) JSON() string {
	return "{" +
		`"id":` + strconv.Itoa(n.ID) +
		`,"collectionID":` + strconv.Quote(n.CollectionID) +
		`,"name":` + strconv.Quote(n.Name) +
		`,"description":` + strconv.Quote(n.Description) +
		`,"imageURI":` + strconv.Quote(n.ImageURI) +
		`,"metadataURI":` + strconv.Quote(n.MetadataURI) +
		`,"creator":` + strconv.Quote(n.Creator.String()) +
		`,"owner":` + strconv.Quote(n.Owner.String()) +
		`,"approved":` + strconv.Quote(n.Approved.String()) +
		`,"listed":` + strconv.FormatBool(n.Listed) +
		`,"listingPrice":` + strconv.FormatInt(n.ListingPrice, 10) +
		"}"
}

func (c Collection) JSON() string {
	return "{" +
		`"id":` + strconv.Quote(c.ID) +
		`,"name":` + strconv.Quote(c.Name) +
		`,"description":` + strconv.Quote(c.Description) +
		`,"creator":` + strconv.Quote(c.Creator.String()) +
		`,"nftCount":` + strconv.Itoa(c.NFTCount) +
		"}"
}
