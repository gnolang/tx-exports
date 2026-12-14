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

var (
	listingsTree        *avl.Tree // PadUint64(tokenID) -> *Listing
	totalSales          uint64
	totalVolumeUgnot    int64
	totalRoyaltiesUgnot int64
)

func init() {
	resetMarket()
}

func resetMarket() {
	listingsTree = avl.NewTree()
	totalSales = 0
	totalVolumeUgnot = 0
	totalRoyaltiesUgnot = 0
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

	author, coAuthor, coAuthorBps, citationBps, hop1, hop2 := hub.GetPostSplitInfo(listing.PostID)
	recs, err := splits.BuildSecondarySaleSplits(
		listing.Seller,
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
	allocs, err := splits.Compute(listing.PriceUgnot, recs)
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
	excess := attached - listing.PriceUgnot
	if excess > 0 {
		b.SendCoins(realmAddr, buyer, chain.NewCoins(chain.NewCoin(DefaultDenom, excess)))
	}

	hub.TransferFrom(cross(cur), listing.Seller, buyer, tokenID)
	listingsTree.Remove(avl.PadUint64(tokenID))

	royaltyPaid := (listing.PriceUgnot * DefaultRoyaltyBps) / splits.BpsDenominator
	totalSales++
	totalVolumeUgnot += listing.PriceUgnot
	totalRoyaltiesUgnot += royaltyPaid

	chain.Emit(
		"EditionSold",
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(listing.PostID, 10),
		"seller", listing.Seller.String(),
		"buyer", buyer.String(),
		"priceUgnot", strconv.FormatInt(listing.PriceUgnot, 10),
		"royaltyUgnot", strconv.FormatInt(royaltyPaid, 10),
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
		`,"totalSales":` + strconv.FormatUint(totalSales, 10) +
		`,"totalVolumeUgnot":` + strconv.FormatInt(totalVolumeUgnot, 10) +
		`,"totalRoyaltiesUgnot":` + strconv.FormatInt(totalRoyaltiesUgnot, 10) +
		`,"royaltyBps":` + strconv.Itoa(DefaultRoyaltyBps) +
		`,"marketAddr":"` + GetMarketAddress() + `"}`
}

func GetListingsJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	listingsTree.ReverseIterate("", "", func(_ string, v any) bool {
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
