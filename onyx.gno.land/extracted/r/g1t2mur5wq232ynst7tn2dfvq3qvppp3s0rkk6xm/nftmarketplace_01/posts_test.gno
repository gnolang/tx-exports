package nftmarketplace_01

import (
	"strings"
	"testing"
)

func TestListingLifecycle(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	nfts = []*NFT{{
		ID:     11,
		Name:   "Listed piece",
		Creator: owner,
		Owner:   owner,
	}}

	testing.SetRealm(testing.NewUserRealm(owner))
	ListNFT(cross(cur), 11, 2500000)
	if !nfts[0].Listed || nfts[0].ListingPrice != 2500000 {
		t.Fatal("listing was not recorded")
	}

	CancelListing(cross(cur), 11)
	if nfts[0].Listed || nfts[0].ListingPrice != 0 {
		t.Fatal("listing was not cancelled")
	}
}

func TestOwnerCanTransferUnlistedNFT(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	recipient := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	nfts = []*NFT{{
		ID:      12,
		Name:    "Transferable piece",
		Creator: owner,
		Owner:   owner,
	}}

	testing.SetRealm(testing.NewUserRealm(owner))
	TransferNFT(cross(cur), 12, recipient)
	if nfts[0].Owner != recipient {
		t.Fatalf("expected owner to become %s, got %s", recipient, nfts[0].Owner)
	}
}

func TestValidNFTInput(cur realm, t *testing.T) {
	if !validNFTInput(
		"Star",
		"A test NFT",
		"ipfs://bafyimage",
		"https://example.com/metadata/1.json",
	) {
		t.Fatal("expected valid NFT metadata")
	}
}

func TestInvalidNFTInput(cur realm, t *testing.T) {
	cases := []struct {
		name        string
		description string
		imageURI    string
		metadataURI string
	}{
		{"", "description", "ipfs://image", "ipfs://metadata"},
		{"name", strings.Repeat("x", maxDescriptionLength+1), "ipfs://image", "ipfs://metadata"},
		{"name", "description", "http://image", "ipfs://metadata"},
		{"name", "description", "ipfs://image", "https://example.com/\x01"},
	}

	for _, testCase := range cases {
		if validNFTInput(testCase.name, testCase.description, testCase.imageURI, testCase.metadataURI) {
			t.Fatalf("expected invalid metadata for %q", testCase.name)
		}
	}
}

func TestNFTJSON(cur realm, t *testing.T) {
	nft := NFT{
		ID:          7,
		Name:        `Night "Sky"`,
		Description: "A test NFT",
		ImageURI:    "ipfs://image",
		MetadataURI: "ipfs://metadata",
		Creator:     address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
		Owner:       address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
		Listed:      true,
		ListingPrice: 1250000,
	}

	got := nft.JSON()
	if !strings.Contains(got, `"name":"Night \"Sky\""`) ||
		!strings.Contains(got, `"listed":true`) ||
		!strings.Contains(got, `"listingPrice":1250000`) {
		t.Fatalf("unexpected NFT JSON: %s", got)
	}
}

func TestMintPriceIsOneGNOT(cur realm, t *testing.T) {
	if GetMintPriceUGNOT() != 1000000 {
		t.Fatalf("expected mint price of 1000000ugnot, got %d", GetMintPriceUGNOT())
	}
}
