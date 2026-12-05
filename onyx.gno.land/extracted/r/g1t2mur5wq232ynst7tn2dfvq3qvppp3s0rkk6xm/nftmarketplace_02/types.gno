package nftmarketplace_02

type NFT struct {
	ID           int
	CollectionID string
	Name         string
	Description  string
	ImageURI     string
	MetadataURI  string
	Creator      address
	Owner        address
	Approved     address
	Listed       bool
	ListingPrice int64
}

type Collection struct {
	ID          string
	Name        string
	Description string
	Creator     address
	NFTCount    int
}
