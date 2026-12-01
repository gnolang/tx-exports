package nftmarketplace

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	gnotDenom     = "ugnot"
	mintPrice     = int64(1000000)
	maxNameLength = 80
	maxDescriptionLength = 500
	maxURILength  = 2048
)

var (
	nfts       []*NFT
	nextNFTID  = 1
	admin      address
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

func TransferNFT(cur realm, id int, recipient address) {
	runtime.AssertOriginCall()
	owner := requireNoPayment(cur)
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
		`,"name":` + strconv.Quote(n.Name) +
		`,"description":` + strconv.Quote(n.Description) +
		`,"imageURI":` + strconv.Quote(n.ImageURI) +
		`,"metadataURI":` + strconv.Quote(n.MetadataURI) +
		`,"creator":` + strconv.Quote(n.Creator.String()) +
		`,"owner":` + strconv.Quote(n.Owner.String()) +
		`,"listed":` + strconv.FormatBool(n.Listed) +
		`,"listingPrice":` + strconv.FormatInt(n.ListingPrice, 10) +
		"}"
}
