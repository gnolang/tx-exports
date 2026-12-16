// Package market implements an on-chain Secondary Edition Marketplace for Byline v4
// GRC721 editions using 100% AVL storage (p/byline/v4/avl). Every secondary sale
// atomically streams a 10% perpetual royalty upstream to the original author, optional
// co-author, and 2-hop Citation Royalty DAG with zero dust and zero realm custody.
package market

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/avl"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/splits"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/svgcard"
	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

const (
	DefaultDenom      = "ugnot"
	DefaultRoyaltyBps = 1000 // 10% perpetual creator + 2-hop citation royalty
	MarketPkgPath     = "gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/market"
)

type Listing struct {
	TokenID      uint64
	PostID       uint64
	Serial       int64
	Seller       address
	PriceUgnot   int64
	ListedHeight int64
}

type Offer struct {
	ID            uint64
	TokenID       uint64
	PostID        uint64
	Serial        int64
	Bidder        address
	PriceUgnot    int64
	CreatedHeight int64
}

type PostOffer struct {
	ID            uint64
	PostID        uint64
	Bidder        address
	PriceUgnot    int64
	CreatedHeight int64
}

type SaleRecord struct {
	ID           uint64
	TokenID      uint64
	PostID       uint64
	Serial       int64
	Seller       address
	Buyer        address
	PriceUgnot   int64
	RoyaltyUgnot int64
	Kind         string
	Height       int64
	Unix         int64
}

var (
	listingsTree        *avl.Tree // PadUint64(tokenID) -> *Listing
	offersTree          *avl.Tree // PadUint64(offerID) -> *Offer
	postOffersTree      *avl.Tree // PadUint64(offerID) -> *PostOffer
	salesTree           *avl.Tree // PadUint64(saleID) -> *SaleRecord
	nextOfferID         uint64 = 1
	nextPostOfferID     uint64 = 1
	nextSaleID          uint64 = 1
	totalSales          uint64
	totalVolumeUgnot    int64
	totalRoyaltiesUgnot int64
)

func init() {
	resetMarket()
}

func resetMarket() {
	listingsTree = avl.NewTree()
	offersTree = avl.NewTree()
	postOffersTree = avl.NewTree()
	salesTree = avl.NewTree()
	nextOfferID = 1
	nextPostOfferID = 1
	nextSaleID = 1
	totalSales = 0
	totalVolumeUgnot = 0
	totalRoyaltiesUgnot = 0
}

func getPostOffer(offerID uint64) (*PostOffer, bool) {
	v, ok := postOffersTree.Get(avl.PadUint64(offerID))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*PostOffer), true
}

func getOffer(offerID uint64) (*Offer, bool) {
	v, ok := offersTree.Get(avl.PadUint64(offerID))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Offer), true
}

func getListing(tokenID uint64) (*Listing, bool) {
	v, ok := listingsTree.Get(avl.PadUint64(tokenID))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Listing), true
}

func GetMarketAddress() string {
	return chain.PackageAddress(MarketPkgPath).String()
}

// ListEdition lists a Byline GRC721 edition for secondary sale.
// The caller must own tokenID and have approved this market realm (Approve or SetApprovalForAll).
func ListEdition(cur realm, tokenID uint64, priceUgnot int64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	if priceUgnot <= 0 {
		panic("listing price must be positive")
	}
	caller := cur.Previous().Address()
	if hub.OwnerOf(tokenID) != caller {
		panic("only token owner can list edition")
	}
	marketAddr := cur.Address()
	if hub.GetApproved(tokenID) != marketAddr && !hub.IsApprovedForAll(caller, marketAddr) {
		panic("market realm is not approved to transfer this edition")
	}

	postID := hub.GetEditionPostID(tokenID)
	serial := hub.GetEditionSerial(tokenID)
	listingsTree.Set(avl.PadUint64(tokenID), &Listing{
		TokenID:      tokenID,
		PostID:       postID,
		Serial:       serial,
		Seller:       caller,
		PriceUgnot:   priceUgnot,
		ListedHeight: runtime.ChainHeight(),
	})

	chain.Emit(
		"EditionListed",
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(postID, 10),
		"seller", caller.String(),
		"priceUgnot", strconv.FormatInt(priceUgnot, 10),
	)
}

// CancelListing removes an active listing from AVL storage.
func CancelListing(cur realm, tokenID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	listing, ok := getListing(tokenID)
	if !ok {
		panic("listing not found")
	}
	caller := cur.Previous().Address()
	if caller != listing.Seller && caller != hub.OwnerOf(tokenID) {
		panic("only seller or current owner can cancel listing")
	}
	listingsTree.Remove(avl.PadUint64(tokenID))

	chain.Emit(
		"ListingCancelled",
		"tokenId", strconv.FormatUint(tokenID, 10),
		"caller", caller.String(),
	)
}

// UpdateListingPrice lets the seller adjust an active listing's price in-place.
func UpdateListingPrice(cur realm, tokenID uint64, newPriceUgnot int64) {
	listing, ok := getListing(tokenID)
	if !ok {
		panic("listing not found")
	}
	caller := cur.Previous().Address()
	if caller != listing.Seller {
		panic("only seller can update listing price")
	}
	if newPriceUgnot <= 0 {
		panic("listing price must be > 0 ugnot")
	}
	listing.PriceUgnot = newPriceUgnot

	chain.Emit(
		"ListingPriceUpdated",
		"tokenId", strconv.FormatUint(tokenID, 10),
		"priceUgnot", strconv.FormatInt(newPriceUgnot, 10),
	)
}

func settleSecondarySale(cur realm, postID, tokenID uint64, seller, buyer address, salePrice, attached int64, kind string) {
	author, coAuthor, coAuthorBps, citationBps, hop1, hop2 := hub.GetPostSplitInfo(postID)
	recs, err := splits.BuildSecondarySaleSplits(
		seller,
		DefaultRoyaltyBps,
		author,
		coAuthor,
		coAuthorBps,
		hop1,
		hop2,
		citationBps,
	)
	if err != nil {
		panic("secondary split error: " + err.Error())
	}
	allocs, err := splits.Compute(salePrice, recs)
	if err != nil {
		panic("secondary compute error: " + err.Error())
	}

	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, DefaultDenom) < attached {
		panic("insufficient ugnot received by market realm")
	}
	for _, a := range splits.Coalesce(allocs) {
		if a.Amount > 0 {
			b.SendCoins(realmAddr, a.Addr, chain.NewCoins(chain.NewCoin(DefaultDenom, a.Amount)))
		}
	}
	excess := attached - salePrice
	if excess > 0 {
		b.SendCoins(realmAddr, buyer, chain.NewCoins(chain.NewCoin(DefaultDenom, excess)))
	}

	hub.TransferFrom(cross(cur), seller, buyer, tokenID)
	listingsTree.Remove(avl.PadUint64(tokenID))

	royaltyPaid := (salePrice * DefaultRoyaltyBps) / splits.BpsDenominator
	totalSales++
	totalVolumeUgnot += salePrice
	totalRoyaltiesUgnot += royaltyPaid

	saleID := nextSaleID
	nextSaleID++
	salesTree.Set(avl.PadUint64(saleID), &SaleRecord{
		ID:           saleID,
		TokenID:      tokenID,
		PostID:       postID,
		Serial:       hub.GetEditionSerial(tokenID),
		Seller:       seller,
		Buyer:        buyer,
		PriceUgnot:   salePrice,
		RoyaltyUgnot: royaltyPaid,
		Kind:         kind,
		Height:       runtime.ChainHeight(),
		Unix:         time.Now().Unix(),
	})

	chain.Emit(
		"EditionSold",
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(postID, 10),
		"seller", seller.String(),
		"buyer", buyer.String(),
		"priceUgnot", strconv.FormatInt(salePrice, 10),
		"royaltyUgnot", strconv.FormatInt(royaltyPaid, 10),
	)
}

// BuyEdition atomically purchases a listed GRC721 edition, transferring 90% to the seller
// and streaming 10% perpetual royalty to the original author, co-author, and 2-hop Citation DAG.
func BuyEdition(cur realm, tokenID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	listing, ok := getListing(tokenID)
	if !ok {
		panic("listing not found")
	}
	buyer := cur.Previous().Address()
	if buyer == listing.Seller {
		panic("seller cannot buy own listing")
	}
	if hub.OwnerOf(tokenID) != listing.Seller {
		listingsTree.Remove(avl.PadUint64(tokenID))
		panic("stale listing: seller no longer owns edition")
	}

	sent := unsafe.OriginSend()
	attached := sent.AmountOf(DefaultDenom)
	if attached < listing.PriceUgnot {
		panic("insufficient ugnot attached for listing price")
	}

	settleSecondarySale(cur, listing.PostID, tokenID, listing.Seller, buyer, listing.PriceUgnot, attached, "listing")
}

// MakeOffer escrows ugnot inside the market realm as a live bid on any edition.
func MakeOffer(cur realm, tokenID uint64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	owner := hub.OwnerOf(tokenID)
	if owner == "" {
		panic("edition not found")
	}
	bidder := cur.Previous().Address()
	if bidder == owner {
		panic("owner cannot make an offer on own edition")
	}
	sent := unsafe.OriginSend()
	attached := sent.AmountOf(DefaultDenom)
	if attached <= 0 {
		panic("offer amount must be > 0 ugnot")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), DefaultDenom) < attached {
		panic("insufficient ugnot received by market realm")
	}

	id := nextOfferID
	nextOfferID++
	offer := &Offer{
		ID:            id,
		TokenID:       tokenID,
		PostID:        hub.GetEditionPostID(tokenID),
		Serial:        hub.GetEditionSerial(tokenID),
		Bidder:        bidder,
		PriceUgnot:    attached,
		CreatedHeight: runtime.ChainHeight(),
	}
	offersTree.Set(avl.PadUint64(id), offer)

	chain.Emit(
		"OfferMade",
		"offerId", strconv.FormatUint(id, 10),
		"tokenId", strconv.FormatUint(tokenID, 10),
		"bidder", bidder.String(),
		"priceUgnot", strconv.FormatInt(attached, 10),
	)
	return id
}

// CancelOffer cancels a bidder's active offer and refunds the escrowed ugnot.
func CancelOffer(cur realm, offerID uint64) {
	offer, ok := getOffer(offerID)
	if !ok {
		panic("offer not found")
	}
	caller := cur.Previous().Address()
	if caller != offer.Bidder {
		panic("only bidder can cancel offer")
	}
	offersTree.Remove(avl.PadUint64(offerID))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), offer.Bidder, chain.NewCoins(chain.NewCoin(DefaultDenom, offer.PriceUgnot)))

	chain.Emit(
		"OfferCancelled",
		"offerId", strconv.FormatUint(offerID, 10),
		"tokenId", strconv.FormatUint(offer.TokenID, 10),
	)
}

// AcceptOffer lets the current edition owner accept an escrowed offer with 90/10 perpetual royalties.
func AcceptOffer(cur realm, offerID uint64) {
	offer, ok := getOffer(offerID)
	if !ok {
		panic("offer not found")
	}
	seller := cur.Previous().Address()
	if hub.OwnerOf(offer.TokenID) != seller {
		panic("only current edition owner can accept offer")
	}
	marketAddr := cur.Address()
	if hub.GetApproved(offer.TokenID) != marketAddr && !hub.IsApprovedForAll(seller, marketAddr) {
		panic("approve market realm before accepting offer")
	}

	offersTree.Remove(avl.PadUint64(offerID))
	settleSecondarySale(cur, offer.PostID, offer.TokenID, seller, offer.Bidder, offer.PriceUgnot, offer.PriceUgnot, "offer")

	chain.Emit(
		"OfferAccepted",
		"offerId", strconv.FormatUint(offerID, 10),
		"tokenId", strconv.FormatUint(offer.TokenID, 10),
		"seller", seller.String(),
		"bidder", offer.Bidder.String(),
		"priceUgnot", strconv.FormatInt(offer.PriceUgnot, 10),
	)
}

func escJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c >= 0x20 {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func GetMarketStatsJSON() string {
	return `{"activeListings":` + strconv.Itoa(listingsTree.Size()) +
		`,"activeOffers":` + strconv.Itoa(offersTree.Size()) +
		`,"activePostOffers":` + strconv.Itoa(postOffersTree.Size()) +
		`,"totalSales":` + strconv.FormatUint(totalSales, 10) +
		`,"totalVolumeUgnot":` + strconv.FormatInt(totalVolumeUgnot, 10) +
		`,"totalRoyaltiesUgnot":` + strconv.FormatInt(totalRoyaltiesUgnot, 10) +
		`,"royaltyBps":` + strconv.Itoa(DefaultRoyaltyBps) +
		`,"marketAddr":"` + GetMarketAddress() + `"}`
}

func GetOffersJSON(tokenID uint64) string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	offersTree.ReverseIterate("", "", func(_ string, v any) bool {
		o := v.(*Offer)
		if tokenID != 0 && o.TokenID != tokenID {
			return false
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":` + strconv.FormatUint(o.ID, 10) +
			`,"tokenId":` + strconv.FormatUint(o.TokenID, 10) +
			`,"postId":` + strconv.FormatUint(o.PostID, 10) +
			`,"serial":` + strconv.FormatInt(o.Serial, 10) +
			`,"postTitle":"` + escJSON(hub.GetPostTitle(o.PostID)) +
			`","authorHandle":"` + escJSON(hub.GetPostAuthorHandle(o.PostID)) +
			`","bidder":"` + o.Bidder.String() +
			`","priceUgnot":` + strconv.FormatInt(o.PriceUgnot, 10) +
			`,"createdHeight":` + strconv.FormatInt(o.CreatedHeight, 10) + `}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func GetListingsJSON() string {
	return GetListingsPageJSON(0, 100)
}

// GetListingsPageJSON returns a bounded, AVL-paginated slice of active listings (newest first).
func GetListingsPageJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	var b strings.Builder
	b.WriteByte('[')
	first := true
	seen := 0
	emitted := 0
	listingsTree.ReverseIterate("", "", func(_ string, v any) bool {
		if seen < offset {
			seen++
			return false
		}
		if emitted >= limit {
			return true
		}
		seen++
		emitted++
		l := v.(*Listing)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"tokenId":` + strconv.FormatUint(l.TokenID, 10) +
			`,"postId":` + strconv.FormatUint(l.PostID, 10) +
			`,"serial":` + strconv.FormatInt(l.Serial, 10) +
			`,"postTitle":"` + escJSON(hub.GetPostTitle(l.PostID)) +
			`","authorHandle":"` + escJSON(hub.GetPostAuthorHandle(l.PostID)) +
			`","seller":"` + l.Seller.String() +
			`","priceUgnot":` + strconv.FormatInt(l.PriceUgnot, 10) +
			`,"royaltyBps":` + strconv.Itoa(DefaultRoyaltyBps) +
			`,"listedHeight":` + strconv.FormatInt(l.ListedHeight, 10) + `}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Byline Secondary Edition Market\n\n")
	b.WriteString("Atomic GRC721 secondary sales with **10% perpetual creator + 2-hop Citation DAG royalties**.\n\n")
	b.WriteString("| Active Listings | Completed Sales | Secondary Volume | Perpetual Royalties |\n")
	b.WriteString("| :---: | :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(listingsTree.Size()) +
		" | " + strconv.FormatUint(totalSales, 10) +
		" | " + svgcard.FormatGNOT(totalVolumeUgnot) +
		" | " + svgcard.FormatGNOT(totalRoyaltiesUgnot) + " |\n\n")

	if listingsTree.Size() == 0 {
		b.WriteString("_No editions currently listed for sale._\n")
		return b.String()
	}
	listingsTree.ReverseIterate("", "", func(_ string, v any) bool {
		l := v.(*Listing)
		b.WriteString("- **Token #" + strconv.FormatUint(l.TokenID, 10) + "** (" + hub.GetPostTitle(l.PostID) + " #" + strconv.FormatInt(l.Serial, 10) + ") · **" + svgcard.FormatGNOT(l.PriceUgnot) + "** · Seller `" + svgcard.ShortAddr(l.Seller.String()) + "`\n")
		return false
	})
	return b.String()
}


// MakePostOffer escrows ugnot as an article-wide floor bid on any edition of postID.
func MakePostOffer(cur realm, postID uint64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	if !hub.PostExists(postID) {
		panic("post not found")
	}
	bidder := cur.Previous().Address()
	sent := unsafe.OriginSend()
	attached := sent.AmountOf(DefaultDenom)
	if attached <= 0 {
		panic("offer amount must be > 0 ugnot")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), DefaultDenom) < attached {
		panic("insufficient ugnot received by market realm")
	}

	id := nextPostOfferID
	nextPostOfferID++
	postOffersTree.Set(avl.PadUint64(id), &PostOffer{
		ID:            id,
		PostID:        postID,
		Bidder:        bidder,
		PriceUgnot:    attached,
		CreatedHeight: runtime.ChainHeight(),
	})

	chain.Emit(
		"PostOfferMade",
		"offerId", strconv.FormatUint(id, 10),
		"postId", strconv.FormatUint(postID, 10),
		"bidder", bidder.String(),
		"priceUgnot", strconv.FormatInt(attached, 10),
	)
	return id
}

// CancelPostOffer cancels an article-wide floor bid and refunds the escrowed ugnot.
func CancelPostOffer(cur realm, offerID uint64) {
	offer, ok := getPostOffer(offerID)
	if !ok {
		panic("post offer not found")
	}
	caller := cur.Previous().Address()
	if caller != offer.Bidder {
		panic("only bidder can cancel post offer")
	}
	postOffersTree.Remove(avl.PadUint64(offerID))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), offer.Bidder, chain.NewCoins(chain.NewCoin(DefaultDenom, offer.PriceUgnot)))

	chain.Emit(
		"PostOfferCancelled",
		"offerId", strconv.FormatUint(offerID, 10),
		"postId", strconv.FormatUint(offer.PostID, 10),
	)
}

// AcceptPostOffer lets any owner of an edition of offer.PostID accept the escrowed floor bid.
func AcceptPostOffer(cur realm, offerID, tokenID uint64) {
	offer, ok := getPostOffer(offerID)
	if !ok {
		panic("post offer not found")
	}
	if hub.GetEditionPostID(tokenID) != offer.PostID {
		panic("edition does not belong to offer post")
	}
	seller := cur.Previous().Address()
	if hub.OwnerOf(tokenID) != seller {
		panic("only current edition owner can accept post offer")
	}
	if seller == offer.Bidder {
		panic("cannot accept own post offer")
	}
	marketAddr := cur.Address()
	if hub.GetApproved(tokenID) != marketAddr && !hub.IsApprovedForAll(seller, marketAddr) {
		panic("approve market realm before accepting offer")
	}

	postOffersTree.Remove(avl.PadUint64(offerID))
	settleSecondarySale(cur, offer.PostID, tokenID, seller, offer.Bidder, offer.PriceUgnot, offer.PriceUgnot, "post_offer")

	chain.Emit(
		"PostOfferAccepted",
		"offerId", strconv.FormatUint(offerID, 10),
		"postId", strconv.FormatUint(offer.PostID, 10),
		"tokenId", strconv.FormatUint(tokenID, 10),
		"seller", seller.String(),
		"bidder", offer.Bidder.String(),
		"priceUgnot", strconv.FormatInt(offer.PriceUgnot, 10),
	)
}

func GetPostOffersJSON(postID uint64) string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	postOffersTree.ReverseIterate("", "", func(_ string, v any) bool {
		o := v.(*PostOffer)
		if postID != 0 && o.PostID != postID {
			return false
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":` + strconv.FormatUint(o.ID, 10) +
			`,"postId":` + strconv.FormatUint(o.PostID, 10) +
			`,"postTitle":"` + escJSON(hub.GetPostTitle(o.PostID)) +
			`","authorHandle":"` + escJSON(hub.GetPostAuthorHandle(o.PostID)) +
			`","bidder":"` + o.Bidder.String() +
			`","priceUgnot":` + strconv.FormatInt(o.PriceUgnot, 10) +
			`,"createdHeight":` + strconv.FormatInt(o.CreatedHeight, 10) + `}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func GetSaleHistoryJSON(postID uint64, limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	var b strings.Builder
	b.WriteByte('[')
	wrote := 0
	salesTree.ReverseIterate("", "", func(_ string, v any) bool {
		s := v.(*SaleRecord)
		if postID != 0 && s.PostID != postID {
			return false
		}
		if wrote > 0 {
			b.WriteByte(',')
		}
		wrote++
		b.WriteString(`{"id":` + strconv.FormatUint(s.ID, 10) +
			`,"tokenId":` + strconv.FormatUint(s.TokenID, 10) +
			`,"postId":` + strconv.FormatUint(s.PostID, 10) +
			`,"serial":` + strconv.FormatInt(s.Serial, 10) +
			`,"postTitle":"` + escJSON(hub.GetPostTitle(s.PostID)) +
			`","authorHandle":"` + escJSON(hub.GetPostAuthorHandle(s.PostID)) +
			`","seller":"` + s.Seller.String() +
			`","buyer":"` + s.Buyer.String() +
			`","priceUgnot":` + strconv.FormatInt(s.PriceUgnot, 10) +
			`,"royaltyUgnot":` + strconv.FormatInt(s.RoyaltyUgnot, 10) +
			`,"kind":"` + escJSON(s.Kind) +
			`","height":` + strconv.FormatInt(s.Height, 10) +
			`,"unix":` + strconv.FormatInt(s.Unix, 10) + `}`)
		return wrote >= limit
	})
	b.WriteByte(']')
	return b.String()
}
