package nftmarketplace_02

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

func TestCreateCollection(cur realm, t *testing.T) {
	creator := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	collections = []*Collection{}
	nextCollectionID = 1

	testing.SetRealm(testing.NewUserRealm(creator))
	CreateCollection(cross(cur), "Genesis Series", "First collection")
	if len(collections) != 1 {
		t.Fatalf("expected 1 collection, got %d", len(collections))
	}
	if collections[0].ID != "1" {
		t.Fatalf("expected collection ID 1, got %s", collections[0].ID)
	}
	if collections[0].Creator != creator {
		t.Fatalf("expected creator %s, got %s", creator, collections[0].Creator)
	}
	if collections[0].NFTCount != 0 {
		t.Fatalf("expected NFTCount 0, got %d", collections[0].NFTCount)
	}
}

func TestCreateCollectionDuplicateID(cur realm, t *testing.T) {
	creator := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	collections = []*Collection{{
		ID:          "1",
		Name:        "Existing",
		Description: "desc",
		Creator:     creator,
		NFTCount:    0,
	}}
	nextCollectionID = 2

	testing.SetRealm(testing.NewUserRealm(creator))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for duplicate collection")
		}
	}()
	CreateCollection(cross(cur), "Duplicate", "desc")
}

func TestApproveNFT(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	approved := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	nfts = []*NFT{{
		ID:      21,
		Creator: owner,
		Owner:   owner,
	}}

	testing.SetRealm(testing.NewUserRealm(owner))
	Approve(cross(cur), approved, "", 21)
	if nfts[0].Approved != approved {
		t.Fatalf("expected approved %s, got %s", approved, nfts[0].Approved)
	}
}

func TestApproveNonOwnerRejected(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	notOwner := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	approved := address("g1a2s3d4f5g6h7j8k9l0q1w2e3r4t5y6u7i8o9p0")
	nfts = []*NFT{{
		ID:      22,
		Creator: owner,
		Owner:   owner,
	}}

	testing.SetRealm(testing.NewUserRealm(notOwner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for non-owner approve")
		}
	}()
	Approve(cross(cur), approved, "", 22)
}

func TestTransferFromByApproved(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	approved := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	recipient := address("g1a2s3d4f5g6h7j8k9l0q1w2e3r4t5y6u7i8o9p0")
	nfts = []*NFT{{
		ID:      23,
		Creator: owner,
		Owner:   owner,
		Approved: approved,
	}}

	testing.SetRealm(testing.NewUserRealm(approved))
	TransferFrom(cross(cur), owner, recipient, "", 23)
	if nfts[0].Owner != recipient {
		t.Fatalf("expected owner %s, got %s", recipient, nfts[0].Owner)
	}
	if nfts[0].Approved.String() != "" {
		t.Fatal("expected approved to be cleared after transfer")
	}
}

func TestOwnerOfGetter(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	nfts = []*NFT{{
		ID:     24,
		Creator: owner,
		Owner:   owner,
	}}

	got := OwnerOf("", 24)
	if got != owner.String() {
		t.Fatalf("expected owner %s, got %s", owner.String(), got)
	}

	got = OwnerOf("", 999)
	if got != "" {
		t.Fatalf("expected empty for missing NFT, got %s", got)
	}
}

func TestIsApprovedGetter(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	approved := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	other := address("g1a2s3d4f5g6h7j8k9l0q1w2e3r4t5y6u7i8o9p0")
	nfts = []*NFT{{
		ID:      25,
		Creator: owner,
		Owner:   owner,
		Approved: approved,
	}}

	if !IsApproved(cross(cur), "", 25, owner) {
		t.Fatal("owner should be approved")
	}
	if !IsApproved(cross(cur), "", 25, approved) {
		t.Fatal("approved address should be approved")
	}
	if IsApproved(cross(cur), "", 25, other) {
		t.Fatal("other address should not be approved")
	}
}

func TestMarketListAndCancel(cur realm, t *testing.T) {
	seller := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	marketAddr := address("g1market00000000000000000000000000")
	nfts = []*NFT{{
		ID:      31,
		CollectionID: "1",
		Creator:  seller,
		Owner:    seller,
		Approved: marketAddr,
	}}
	listings = []*Listing{}

	testing.SetRealm(testing.NewUserRealm(seller))
	List(cross(cur), "1", 31, 2500000, 0)
	if len(listings) != 1 {
		t.Fatalf("expected 1 listing, got %d", len(listings))
	}
	if listings[0].Price != 2500000 {
		t.Fatalf("expected price 2500000, got %d", listings[0].Price)
	}

	Cancel(cross(cur), "1", 31)
	if len(listings) != 0 {
		t.Fatalf("expected 0 listings after cancel, got %d", len(listings))
	}
}

func TestMarketListNonOwnerRejected(cur realm, t *testing.T) {
	seller := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	notOwner := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")
	marketAddr := address("g1market00000000000000000000000000")
	nfts = []*NFT{{
		ID:           32,
		CollectionID: "1",
		Creator:      seller,
		Owner:        seller,
		Approved:     marketAddr,
	}}
	listings = []*Listing{}

	testing.SetRealm(testing.NewUserRealm(notOwner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for non-owner list")
		}
	}()
	List(cross(cur), "1", 32, 2500000, 0)
}

func TestMarketListNotApprovedRejected(cur realm, t *testing.T) {
	owner := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	nfts = []*NFT{{
		ID:           33,
		CollectionID: "1",
		Creator:      owner,
		Owner:        owner,
		Approved:     address{},
	}}
	listings = []*Listing{}

	testing.SetRealm(testing.NewUserRealm(owner))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for not-approved list")
		}
	}()
	List(cross(cur), "1", 33, 2500000, 0)
}

func TestGetFeeAndEstimateFee(cur realm, t *testing.T) {
	admin := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	feeMode = "percent"
	feeValue = 250

	testing.SetRealm(testing.NewUserRealm(admin))
	SetFee(cross(cur), "percent", 500)
	got := GetFee()
	if got != "percent|500" {
		t.Fatalf("expected fee percent|500, got %s", got)
	}

	estimated := EstimateFee(1000000)
	expected := int64(50000) // 5% of 1,000,000
	if estimated != expected {
		t.Fatalf("expected estimated fee %d, got %d", expected, estimated)
	}
}

func TestSetFeeNonAdminRejected(cur realm, t *testing.T) {
	admin := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	notAdmin := address("g1zzqd6phlfx0a809vhmykg5c6m44ap9756s7cjj")

	testing.SetRealm(testing.NewUserRealm(notAdmin))
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected panic for non-admin set fee")
		}
	}()
	SetFee(cross(cur), "percent", 100)
}

func TestGetListingsPage(cur realm, t *testing.T) {
	seller := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	marketAddr := address("g1market00000000000000000000000000")
	nfts = []*NFT{
		{ID: 41, CollectionID: "1", Creator: seller, Owner: seller, Approved: marketAddr},
		{ID: 42, CollectionID: "1", Creator: seller, Owner: seller, Approved: marketAddr},
	}
	listings = []*Listing{
		{CollectionID: "1", TokenID: 41, Seller: seller, Price: 1000000, ExpiresAt: 0},
		{CollectionID: "1", TokenID: 42, Seller: seller, Price: 2000000, ExpiresAt: 0},
	}

	got := GetListingsPage(0, 10)
	parts := strings.Split(got, "|")
	if len(parts) != 10 {
		t.Fatalf("expected 10 parts, got %d", len(parts))
	}
	if parts[0] != "1" || parts[1] != "41" {
		t.Fatalf("unexpected first listing: %s", got)
	}
}

func TestGetRealmAddress(cur realm, t *testing.T) {
	got := GetRealmAddress(cross(cur))
	if got == "" {
		t.Fatal("expected non-empty realm address")
	}
}
