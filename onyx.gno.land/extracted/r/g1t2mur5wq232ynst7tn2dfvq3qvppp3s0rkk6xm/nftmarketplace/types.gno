package nftmarketplace

type NFT struct {
	ID           int
	Name         string
	Description  string
	ImageURI     string
	MetadataURI  string
	Creator      address
	Owner        address
	Listed       bool
	ListingPrice int64
}
