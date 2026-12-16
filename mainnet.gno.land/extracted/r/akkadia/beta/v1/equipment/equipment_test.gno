package equipment

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/metadata/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/akkadia/beta/admin"
)

func setupEquipment(cur realm) {
	token, ledger = grc721.NewToken("Test Equipment", "TEST", 0, cur)
	tokenMetadata, metadataLedger = metadata.NewMetadata(ledger)
	mintRealms = avl.NewTree()
	latestTokenID = 0
	uriTemplate = ""
	setupAdmin(cur)
}

func TestTokenURITemplate(cur realm, t *testing.T) {
	setupEquipment(cur)
	Mint(cross(cur), testOwner, 1101000, "{}")
	uassert.Equal(t, "", TokenURI("1"))

	template := "https://assets.example.com/{definitionId}/icon-{definitionId}.png"
	SetURITemplate(cross(cur), template)
	uassert.Equal(t, "https://assets.example.com/1101000/icon-1101000.png", TokenURI("1"))
	Mint(cross(cur), testOwner, 72, "{}")
	uassert.Equal(t, "https://assets.example.com/72/icon-72.png", TokenURI("2"))

	SetURITemplate(cross(cur), "https://cdn.example.com/{definitionId}.png")
	for _, invalid := range []string{"https://cdn.example.com/{tokenId}.png", strings.Repeat("a", 2048) + "{definitionId}"} {
		uassert.AbortsWithMessage(t, cur, "invalid equipment URI template", func() { SetURITemplate(cross(cur), invalid) })
	}
	testing.SetRealm(testing.NewUserRealm(testOwner))
	uassert.AbortsWithMessage(t, cur, "admin access required", func() { SetURITemplate(cross(cur), "") })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/akkadia/beta/admin_relay"))
	uassert.AbortsWithMessage(t, cur, "contract calls not allowed: function must be called directly by user", func() { SetURITemplate(cross(cur), "") })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.Equal(t, "https://cdn.example.com/1101000.png", TokenURI("1"))
	Burn(cross(cur), 1)
	uassert.PanicsWithMessage(t, cur, "equipment not found", func() { TokenURI("1") })
	uassert.PanicsWithMessage(t, cur, "invalid equipment token id", func() { TokenURI("invalid") })
	SetURITemplate(cross(cur), "")
	uassert.Equal(t, "", TokenURI("2"))
}

func TestOwnershipAndTokenDetails(cur realm, t *testing.T) {
	setupEquipment(cur)
	first := Mint(cross(cur), testOwner, 1101000, `{"power":12}`)
	second := Mint(cross(cur), testOwner, 1101000, "{}")
	uassert.Equal(t, uint64(1), first)
	uassert.Equal(t, uint64(2), second)
	attrs := GetMetadata(first)
	attrs["data"] = "{}"
	uassert.Equal(t, `{"power":12}`, GetMetadata(first)["data"])
	createdAt := attrs["createdAt"]
	data := `{"power":13,"gems":["red","blue"],"definitionId":0}`
	SetMetadata(cross(cur), first, data)
	uassert.Equal(t, int64(2), BalanceOf(testOwner))
	row := ListByIDs("1").Rows[0]
	uassert.Equal(t, "1101000", row["definitionId"])
	uassert.Equal(t, data, row["data"])
	uassert.Equal(t, createdAt, row["createdAt"])
	uassert.Equal(t, 6, len(row))
	stored, err := tokenMetadata.TokenMetadata("1")
	uassert.True(t, err == nil)
	expected := []metadata.Trait{
		{TraitType: "definitionId", Value: "1101000"},
		{TraitType: "createdAt", Value: createdAt},
		{TraitType: "data", Value: data},
	}
	uassert.Equal(t, len(expected), len(stored.Attributes))
	for i, trait := range expected {
		uassert.Equal(t, trait.TraitType, stored.Attributes[i].TraitType)
		uassert.Equal(t, trait.Value, stored.Attributes[i].Value)
	}
	uassert.Equal(t, "1101000", GetMetadata(first)["definitionId"])
	testing.SetRealm(testing.NewUserRealm(testOwner))
	Approve(cross(cur), testOther, first)
	testing.SetRealm(testing.NewUserRealm(testOther))
	uassert.AbortsWithMessage(t, cur, "owner, admin or operator required", func() { Burn(cross(cur), first) })
	TransferFrom(cross(cur), testOwner, testOther, first)
	uassert.Equal(t, address(""), GetApproved(first))
	uassert.Equal(t, testOwner, OwnerOf(second))
	uassert.Equal(t, int64(1), BalanceOf(testOwner))
	Burn(cross(cur), first)
	uassert.False(t, tokenMetadata.HasMetadata("1"))
	uassert.True(t, tokenMetadata.HasMetadata("2"))
	uassert.Equal(t, int64(1), TotalSupply())
	batch := ListByIDs("1,2,999,2")
	uassert.Equal(t, 4, batch.Total)
	rows := batch.Rows
	uassert.Equal(t, "false", rows[0]["exists"])
	uassert.Equal(t, "true", rows[1]["exists"])
	uassert.Equal(t, "false", rows[2]["exists"])
	uassert.Equal(t, "2", rows[3]["tokenId"])
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.Equal(t, uint64(3), Mint(cross(cur), testOwner, 1, "{}"))
}

func TestSetMetadataPreservesOtherFields(cur realm, t *testing.T) {
	setupEquipment(cur)
	id := Mint(cross(cur), testOwner, 7, "{}")
	record, err := tokenMetadata.TokenMetadata("1")
	uassert.True(t, err == nil)
	record.Name = "Iron sword"
	record.Attributes = append([]metadata.Trait{{TraitType: "rarity", Value: "rare"}}, record.Attributes...)
	uassert.True(t, metadataLedger.SetTokenMetadata("1", record) == nil)

	SetMetadata(cross(cur), id, `{"level":2}`)
	updated, err := tokenMetadata.TokenMetadata("1")
	uassert.True(t, err == nil)
	uassert.Equal(t, record.Name, updated.Name)
	uassert.Equal(t, "rare", updated.Attributes[0].Value)
	uassert.Equal(t, `{"level":2}`, GetMetadata(id)["data"])
}

func TestMetadataAndIDLimits(cur realm, t *testing.T) {
	setupEquipment(cur)
	for _, data := range []string{"", "{", `{"a":}`} {
		uassert.AbortsWithMessage(t, cur, "invalid equipment JSON data", func() { Mint(cross(cur), testOwner, 1, data) })
	}
	uassert.AbortsWithMessage(t, cur, "equipment data exceeds size limit", func() { Mint(cross(cur), testOwner, 1, strings.Repeat(" ", 16384)+"{}") })
	uassert.Equal(t, uint64(0), GetLatestTokenID())
	latestTokenID = 18446744073709551614
	id := Mint(cross(cur), testOwner, 1, "{}")
	uassert.Equal(t, "18446744073709551615", ListByIDs(strconv.FormatUint(id, 10)).Rows[0]["tokenId"])
	uassert.AbortsWithMessage(t, cur, "token id exhausted", func() { Mint(cross(cur), testOwner, 1, "{}") })
}

func TestMarketAndIssuerAuthority(cur realm, t *testing.T) {
	setupEquipment(cur)
	id := Mint(cross(cur), testOwner, 1, "{}")
	path := "gno.land/r/akkadia/beta/test_market"
	testing.SetRealm(testing.NewUserRealm(testOwner))
	SetApprovalForAll(cross(cur), chain.PackageAddress(path), true)
	testing.SetRealm(testing.NewCodeRealm(path))
	TransferFrom(cross(cur), testOwner, testOther, id)
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewCodeRealm(path))
	uassert.AbortsWithMessage(t, cur, "contract calls not allowed: function must be called directly by user", func() { Mint(cross(cur), testOwner, 1, "{}") })
	uassert.Equal(t, testOther, OwnerOf(id))
}

func TestMintRealmAuthority(cur realm, t *testing.T) {
	setupEquipment(cur)
	path := "gno.land/r/akkadia/beta/test_minter"
	SetMintRealm(cross(cur), path, true)
	uassert.Equal(t, 1, ListMintRealms(2, 1).Total)
	uassert.Equal(t, 0, len(ListMintRealms(2, 1).Rows))
	uassert.Equal(t, path, ListMintRealms(1, 1).Rows[0]["path"])
	testing.SetOriginCaller(testOwner)
	uassert.AbortsWithMessage(t, cur, "mint realm required", func() { MintFromRealm(cross(cur), testOwner, 1) })
	testing.SetRealm(testing.NewCodeRealm(path))
	uassert.AbortsWithMessage(t, cur, "owner must be origin caller", func() { MintFromRealm(cross(cur), testOther, 1) })
	id := MintFromRealm(cross(cur), testOwner, 1)
	uassert.Equal(t, testOwner, OwnerOf(id))
	uassert.Equal(t, "{}", GetMetadata(id)["data"])
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	SetMintRealm(cross(cur), path, false)
	testing.SetRealm(testing.NewCodeRealm(path))
	uassert.AbortsWithMessage(t, cur, "mint realm required", func() { MintFromRealm(cross(cur), testOwner, 1) })
	uassert.Equal(t, int64(1), TotalSupply())
}

func TestAdminAndOperatorBurnAuthorityAndAccounting(cur realm, t *testing.T) {
	setupEquipment(cur)
	id := Mint(cross(cur), testOwner, 1101000, `{"power":12}`)
	testing.SetRealm(testing.NewUserRealm(testOwner))
	SetApprovalForAll(cross(cur), testOther, true)
	testing.SetRealm(testing.NewUserRealm(testOther))
	uassert.AbortsWithMessage(t, cur, "owner, admin or operator required", func() { Burn(cross(cur), id) })
	uassert.Equal(t, testOwner, OwnerOf(id))
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/akkadia/beta/admin_relay"))
	uassert.AbortsWithMessage(t, cur, "contract calls not allowed: function must be called directly by user", func() { Burn(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	uassert.AbortsWithMessage(t, cur, "attached coins not allowed", func() { Burn(cross(cur), id) })
	testing.SetOriginSend(chain.Coins{})
	Burn(cross(cur), id)
	uassert.Equal(t, false, Has(id))
	uassert.Equal(t, "false", ListByIDs(strconv.FormatUint(id, 10)).Rows[0]["exists"])
	uassert.PanicsWithMessage(t, cur, "equipment not found", func() { GetMetadata(id) })
	uassert.Equal(t, int64(0), TotalSupply())
	uassert.Equal(t, int64(0), BalanceOf(testOwner))
	second := Mint(cross(cur), testOwner, 1101000, "{}")
	uassert.Equal(t, uint64(2), second)
	admin.SetOperator(cross(cur), testOther)
	testing.SetRealm(testing.NewUserRealm(testOther))
	Burn(cross(cur), second)
	uassert.Equal(t, false, Has(second))
	uassert.Equal(t, int64(0), TotalSupply())
	uassert.Equal(t, int64(0), BalanceOf(testOwner))
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	admin.UnsetOperator(cross(cur), testOther)
}
