package nftmarketplace_01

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
	maxFeePercentBPS     = 5000 // 50%
)

var (
	nfts        []*NFT
	nextNFTID   = 1
	admin       address
	realmPaused bool
	feeMode     string // "flat" or "percent"
	feeValue    int64  // ugnot flat, or basis points for percent
	collections map[string]*Collection
	nftPrices   map[int]*NFTPrices
)

func init(cur realm) {
	admin = cur.Previous().Address()
	feeMode = "flat"
	feeValue = 0
	collections = map[string]*Collection{}
	nftPrices = map[int]*NFTPrices{}
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("only the deployer may perform this action")
	}
}

func MintNFT(cur realm, name, description, imageURI, metadataURI string) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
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
	if realmPaused {
		panic("marketplace is paused")
	}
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
	if realmPaused {
		panic("marketplace is paused")
	}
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
	if realmPaused {
		panic("marketplace is paused")
	}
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
	if realmPaused {
		panic("marketplace is paused")
	}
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

	price := nft.ListingPrice
	seller := nft.Owner

	platformFee := calculateFee(price, feeMode, feeValue)
	royalty := calculateRoyalty(price, nft.RoyaltyBPS)
	sellerPayout := price - platformFee - royalty

	nft.Owner = buyer
	nft.Listed = false
	nft.ListingPrice = 0

	updateCollectionStats(nft.CollectionID, price, price <= getCollectionFloorPrice(nft.CollectionID))
	updateNFTPrices(id, price, 0)

	if sellerPayout > 0 {
		sendRealmCoins(cur, seller, sellerPayout)
	}
	if royalty > 0 {
		sendRealmCoins(cur, nft.Creator, royalty)
	}
	if platformFee > 0 {
		sendRealmCoins(cur, admin, platformFee)
	}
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
		`,"listingType":` + strconv.Quote(n.ListingType) +
		`,"listingExpiresAt":` + strconv.FormatInt(n.ListingExpiresAt, 10) +
		`,"royaltyBPS":` + strconv.FormatInt(n.RoyaltyBPS, 10) +
		"}"
}

func calculateFee(price int64, mode string, value int64) int64 {
	if mode == "flat" {
		if value > price {
			return price
		}
		return value
	}
	return (price * value) / 10000
}

func calculateRoyalty(price int64, bps int64) int64 {
	if bps <= 0 {
		return 0
	}
	return (price * bps) / 10000
}

func StartDutchAuction(cur realm, id int, startPrice int64, duration int64) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	seller := requireNoPayment(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != seller {
		panic("only the owner can auction this NFT")
	}
	if nft.Listed {
		panic("NFT is already listed")
	}
	if startPrice <= 0 {
		panic("start price must be greater than zero")
	}

	nft.Listed = true
	nft.ListingPrice = startPrice
	nft.ListingType = "dutch"
	nft.ListingExpiresAt = startPrice + duration

	nftPrices[id] = &NFTPrices{
		NFTID:         id,
		FloorPrice:    startPrice,
		LastSalePrice: startPrice,
		PriceHistory: []PricePoint{
			{Timestamp: 0, Price: startPrice},
		},
	}
}

func DutchAuctionCurrentPrice(id int) int64 {
	nft := findNFT(id)
	if nft == nil || nft.ListingType != "dutch" {
		return 0
	}
	return nft.ListingPrice
}

func DutchAuctionBuy(cur realm, id int) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	buyer := requireDirectUser(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.ListingType != "dutch" || !nft.Listed {
		panic("NFT is not a Dutch auction listing")
	}
	if nft.Owner == buyer {
		panic("seller cannot buy their own NFT")
	}

	currentPrice := nft.ListingPrice
	requirePayment(currentPrice)

	price := currentPrice
	seller := nft.Owner

	platformFee := calculateFee(price, feeMode, feeValue)
	royalty := calculateRoyalty(price, nft.RoyaltyBPS)
	sellerPayout := price - platformFee - royalty

	nft.Owner = buyer
	nft.Listed = false
	nft.ListingType = ""
	nft.ListingPrice = 0

	updateCollectionStats(nft.CollectionID, price, price <= getCollectionFloorPrice(nft.CollectionID))
	updateNFTPrices(id, price, 0)

	if sellerPayout > 0 {
		sendRealmCoins(cur, seller, sellerPayout)
	}
	if royalty > 0 {
		sendRealmCoins(cur, nft.Creator, royalty)
	}
	if platformFee > 0 {
		sendRealmCoins(cur, admin, platformFee)
	}
}

func PlaceBid(cur realm, id int, bidAmount int64) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	bidder := requireDirectUser(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.ListingType != "english" || !nft.Listed {
		panic("NFT is not an English auction listing")
	}
	if bidder == nft.Owner {
		panic("seller cannot bid on their own NFT")
	}
	if bidAmount <= nft.ListingPrice {
		panic("bid must be higher than current price")
	}
	if bidAmount <= 0 {
		panic("bid amount must be greater than zero")
	}

	now := int64(0)
	expiresAt := nft.ListingExpiresAt
	if now > expiresAt - 600 {
		expiresAt = now + 600
	}

	nft.ListingPrice = bidAmount
	nft.ListingExpiresAt = expiresAt

	updateNFTPrices(id, bidAmount, now)
}

func InstantSell(cur realm, id int) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	seller := requireDirectUser(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != seller {
		panic("only the owner can instant sell this NFT")
	}
	if nft.Listed {
		panic("cancel existing listing before instant sell")
	}

	floorPrice := getCollectionFloorPrice(nft.CollectionID)
	if floorPrice <= 0 {
		panic("no floor price available for instant sell")
	}

	sellPrice := (floorPrice * 9000) / 10000
	if sellPrice <= 0 {
		panic("calculated instant sell price is invalid")
	}

	requirePayment(sellPrice)

	price := sellPrice

	platformFee := calculateFee(price, feeMode, feeValue)
	royalty := calculateRoyalty(price, nft.RoyaltyBPS)
	sellerPayout := price - platformFee - royalty

	nft.Owner = address("")
	nft.Listed = false
	nft.ListingType = ""
	nft.ListingPrice = 0

	updateCollectionStats(nft.CollectionID, price, true)
	updateNFTPrices(id, price, 0)

	if sellerPayout > 0 {
		sendRealmCoins(cur, seller, sellerPayout)
	}
	if royalty > 0 {
		sendRealmCoins(cur, nft.Creator, royalty)
	}
	if platformFee > 0 {
		sendRealmCoins(cur, admin, platformFee)
	}
}

func GetFloorPrice(collectionID string) int64 {
	ensureMapsInit()
	c, ok := collections[collectionID]
	if !ok {
		return 0
	}
	return c.FloorPrice
}

func GetCollectionStats(collectionID string) string {
	ensureMapsInit()
	c, ok := collections[collectionID]
	if !ok {
		return "{}"
	}
	return "{" +
		`"collectionID":` + strconv.Quote(collectionID) +
		`,"floorPrice":` + strconv.FormatInt(c.FloorPrice, 10) +
		`,"volume24h":` + strconv.FormatInt(c.Volume24h, 10) +
		`,"saleCount":` + strconv.Itoa(c.SaleCount) +
		`,"lastSalePrice":` + strconv.FormatInt(c.LastSalePrice, 10) +
		`,"lastSaleAt":` + strconv.FormatInt(c.LastSaleAt, 10) +
		"}"
}

func GetNFTPriceHistory(id int) string {
	ensureMapsInit()
	p, ok := nftPrices[id]
	if !ok {
		return "[]"
	}
	output := "["
	for i, pt := range p.PriceHistory {
		if i > 0 {
			output += ","
		}
		output += "{" +
			`"timestamp":` + strconv.FormatInt(pt.Timestamp, 10) +
			`,"price":` + strconv.FormatInt(pt.Price, 10) +
			"}"
		i++
	}
	return output + "]"
}

func GetNFTStats(id int) string {
	ensureMapsInit()
	p, ok := nftPrices[id]
	if !ok {
		return "{}"
	}
	return "{" +
		`"nftID":` + strconv.Itoa(id) +
		`,"floorPrice":` + strconv.FormatInt(p.FloorPrice, 10) +
		`,"lastSalePrice":` + strconv.FormatInt(p.LastSalePrice, 10) +
		`,"totalVolume":` + strconv.FormatInt(p.TotalVolume, 10) +
		`,"saleCount":` + strconv.Itoa(p.SaleCount) +
		"}"
}

func CreateCollection(cur realm, id, name, symbol string) {
	requireAdmin(cur)
	ensureMapsInit()
	for _, c := range collections {
		if c.ID == id {
			panic("collection already exists")
		}
	}
	collections[id] = &Collection{
		ID:        id,
		Name:      name,
		Symbol:    symbol,
		Creator:   cur.Previous().Address(),
		Supply:    0,
		RoyaltyBPS: 0,
	}
}

func Approve(cur realm, to address, id int) {
	runtime.AssertOriginCall()
	owner := requireNoPayment(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != owner {
		panic("only the owner can approve this NFT")
	}
	nft.Approved = to
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	runtime.AssertOriginCall()
	owner := requireNoPayment(cur)
	if operator == owner {
		panic("cannot approve self as operator")
	}
}

func SetPaused(cur realm, paused bool) {
	requireAdmin(cur)
	realmPaused = paused
}

func SetFee(cur realm, mode string, value int64) {
	requireAdmin(cur)
	if mode != "flat" && mode != "percent" {
		panic("invalid fee mode")
	}
	if mode == "percent" && value > maxFeePercentBPS {
		panic("fee exceeds 50% cap")
	}
	feeMode = mode
	feeValue = value
}

func Withdraw(cur realm, amount int64) {
	requireAdmin(cur)
	sendRealmCoins(cur, admin, amount)
}

func ImportNFT(cur realm, id int, collectionID string) {
	runtime.AssertOriginCall()
	owner := requireNoPayment(cur)
	nft := findNFT(id)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != owner {
		panic("only the owner can import this NFT")
	}
	if nft.Listed {
		panic("cancel the listing before importing this NFT")
	}
	if nft.CollectionID == collectionID {
		panic("NFT is already in this collection")
	}
	if collectionID != "" {
		_, exists := collections[collectionID]
		if !exists {
			panic("collection does not exist")
		}
	}
	oldCollectionID := nft.CollectionID
	nft.CollectionID = collectionID
	if oldCollectionID != "" && oldCollectionID != collectionID {
		if oldC, ok := collections[oldCollectionID]; ok {
			if oldC.Supply > 0 {
				oldC.Supply--
			}
		}
	}
	if collectionID != "" {
		if c, ok := collections[collectionID]; ok {
			c.Supply++
		}
	}
}

func GetNFTsByOwner(owner address) string {
	ensureMapsInit()
	var entries []string
	for _, nft := range nfts {
		if nft.Owner == owner {
			entries = append(entries, strconv.Itoa(nft.ID)+"|"+nft.Name+"|"+nft.CollectionID+"|"+strconv.FormatBool(nft.Listed)+"|"+strconv.FormatInt(nft.ListingPrice, 10))
		}
	}
	return strings.Join(entries, ";")
}

func ensureMapsInit() {
	if collections == nil {
		collections = map[string]*Collection{}
	}
	if nftPrices == nil {
		nftPrices = map[int]*NFTPrices{}
	}
}

func getCollectionFloorPrice(collectionID string) int64 {
	ensureMapsInit()
	c, ok := collections[collectionID]
	if !ok {
		return 0
	}
	return c.FloorPrice
}

func updateCollectionStats(collectionID string, salePrice int64, isNewFloor bool) {
	ensureMapsInit()
	c, ok := collections[collectionID]
	if !ok {
		c = &Collection{ID: collectionID}
		collections[collectionID] = c
	}
	if isNewFloor || c.FloorPrice == 0 || salePrice < c.FloorPrice {
		c.FloorPrice = salePrice
	}
	c.Volume24h += salePrice
	c.SaleCount++
	c.LastSalePrice = salePrice
	c.LastSaleAt = 0
}

func updateNFTPrices(nftID int, salePrice int64, saleTimestamp int64) {
	ensureMapsInit()
	p, ok := nftPrices[nftID]
	if !ok {
		p = &NFTPrices{NFTID: nftID}
		nftPrices[nftID] = p
	}
	p.PriceHistory = append(p.PriceHistory, PricePoint{
		Timestamp: saleTimestamp,
		Price:     salePrice,
	})
	if p.FloorPrice == 0 || salePrice < p.FloorPrice {
		p.FloorPrice = salePrice
	}
	p.LastSalePrice = salePrice
	p.TotalVolume += salePrice
	p.SaleCount++
}
