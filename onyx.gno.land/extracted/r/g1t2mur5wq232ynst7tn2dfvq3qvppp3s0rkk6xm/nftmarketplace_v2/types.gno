package nftmarketplace_v2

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
	RoyaltyBPS     int64
}

type Collection struct {
	ID       string
	Name     string
	Symbol   string
	Creator  address
	Supply   int
}
