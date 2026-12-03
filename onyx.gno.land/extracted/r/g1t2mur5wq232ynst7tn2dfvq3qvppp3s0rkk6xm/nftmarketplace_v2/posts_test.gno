package nftmarketplace_v2

import (
	"strings"
	"testing"
)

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
		ID:           7,
		Name:         `Night "Sky"`,
		Description:  "A test NFT",
		ImageURI:     "ipfs://image",
		MetadataURI:  "ipfs://metadata",
		Creator:      address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
		Owner:        address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
	}

	got := nft.JSON()
	if !strings.Contains(got, `"name":"Night \"Sky\""`) {
		t.Fatalf("unexpected NFT JSON: %s", got)
	}
}

func TestMintPriceIsTenGNOT(cur realm, t *testing.T) {
	if GetMintPriceUGNOT() != 10000000 {
		t.Fatalf("expected mint price of 10000000ugnot, got %d", GetMintPriceUGNOT())
	}
}

func TestNFTJSONIncludesRoyalty(cur realm, t *testing.T) {
	nft := NFT{
		ID:          7,
		Name:        "Royalties",
		Description: "A test NFT",
		ImageURI:    "ipfs://image",
		MetadataURI:  "ipfs://metadata",
		Creator:     address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
		Owner:       address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
		RoyaltyBPS:  250,
	}

	got := nft.JSON()
	if !strings.Contains(got, `"royaltyBPS":250`) {
		t.Fatalf("expected royaltyBPS in JSON, got %s", got)
	}
}

func TestGetRoyaltyBPS(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	nfts = []*NFT{{
		ID:         21,
		Name:       "Royalty piece",
		Creator:    owner,
		Owner:      owner,
		RoyaltyBPS: 500,
	}}

	if got := GetRoyaltyBPS(21); got != 500 {
		t.Fatalf("expected royaltyBPS 500, got %d", got)
	}
	if got := GetRoyaltyBPS(999); got != 0 {
		t.Fatalf("expected 0 for unknown NFT, got %d", got)
	}
}

func TestSetRoyaltyBPSValid(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	nfts = []*NFT{{
		ID:         43,
		Name:       "Royalty valid",
		Creator:    owner,
		Owner:      owner,
		RoyaltyBPS: 0,
	}}

	testing.SetRealm(testing.NewUserRealm(owner))
	SetRoyaltyBPS(cross(cur), 43, 750)
	if nfts[0].RoyaltyBPS != 750 {
		t.Fatalf("expected royaltyBPS 750, got %d", nfts[0].RoyaltyBPS)
	}
}

func TestValidRoyaltyBPSRange(cur realm, t *testing.T) {
	if !validRoyaltyBPS(0) {
		t.Fatal("expected 0 to be valid royaltyBPS")
	}
	if !validRoyaltyBPS(250) {
		t.Fatal("expected 250 to be valid royaltyBPS")
	}
	if validRoyaltyBPS(maxRoyaltyBPS + 1) {
		t.Fatalf("expected %d to be invalid royaltyBPS", maxRoyaltyBPS+1)
	}
	if validRoyaltyBPS(-1) {
		t.Fatal("expected -1 to be invalid royaltyBPS")
	}
}
