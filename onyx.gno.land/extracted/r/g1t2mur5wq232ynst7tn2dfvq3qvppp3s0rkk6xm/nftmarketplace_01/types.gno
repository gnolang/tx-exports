package nftmarketplace_01

type NFT struct {
	ID             int
	CollectionID   string
	Name           string
	Description    string
	ImageURI       string
	MetadataURI    string
	Creator        address
	Owner          address
	Approved       address
	ApprovedForAll map[address]bool
	Listed         bool
	ListingPrice   int64
	ListingType    string
	ListingExpiresAt int64
	RoyaltyBPS     int64
}

type Collection struct {
	ID        string
	Name      string
	Symbol    string
	Creator   address
	Supply    int
	RoyaltyBPS int64
	FloorPrice  int64
	Volume24h   int64
	SaleCount   int
	LastSalePrice int64
	LastSaleAt  int64
}

type CollectionStats struct {
	FloorPrice    int64
	Volume24h     int64
	SaleCount     int
	LastSalePrice int64
	LastSaleAt    int64
}

type NFTPrices struct {
	NFTID         int
	PriceHistory  []PricePoint
	FloorPrice    int64
	LastSalePrice int64
	TotalVolume   int64
	SaleCount     int
}

type PricePoint struct {
	Timestamp int64
	Price     int64
}