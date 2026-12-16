package equipment

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/akkadia/beta/accesscontrol"
	"gno.land/p/nt/grc721/metadata/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/r/akkadia/beta/admin"
)

var (
	token          *grc721.Token
	ledger         *grc721.PrivateLedger
	tokenMetadata  *metadata.Metadata
	metadataLedger *metadata.Ledger
	latestTokenID  uint64
	uriTemplate    string
)

const definitionIDPlaceholder = "{definitionId}"

func init(cur realm) {
	token, ledger = grc721.NewToken("Akkadia Beta Equipment", "AEQP", 0, cur)
	tokenMetadata, metadataLedger = metadata.NewMetadata(ledger)
}

func Mint(cur realm, recipient address, definitionID uint32, data string) uint64 {
	assertIssuer(0, cur)
	assertData(data)
	return mint(recipient, definitionID, data)
}

func MintFromRealm(cur realm, recipient address, definitionID uint32) uint64 {
	assertMintRealmCaller(0, cur, recipient)
	return mint(recipient, definitionID, "{}")
}

func mint(recipient address, definitionID uint32, data string) uint64 {
	assertAddress(recipient)
	if latestTokenID == 18446744073709551615 {
		panic("token id exhausted")
	}
	id := latestTokenID + 1
	tid := grc721.TokenID(strconv.FormatUint(id, 10))
	if err := ledger.Mint(recipient, tid); err != nil {
		panic(err.Error())
	}
	definition := strconv.FormatUint(uint64(definitionID), 10)
	record := metadata.Data{Attributes: []metadata.Trait{
		{TraitType: "definitionId", Value: definition},
		{TraitType: "createdAt", Value: strconv.FormatInt(time.Now().Unix(), 10)},
		{TraitType: "data", Value: data},
	}}
	if err := metadataLedger.SetTokenMetadata(tid, record); err != nil {
		panic(err.Error())
	}
	latestTokenID = id
	chain.Emit("MintEquipment", "tokenId", strconv.FormatUint(id, 10), "definitionId", definition, "owner", recipient.String())
	return id
}

func Burn(cur realm, id uint64) {
	caller := accesscontrol.MustGetUserCaller(0, cur)
	assertNoCoins()
	owner := OwnerOf(id)
	if caller != owner && !admin.IsAdmin(caller) && !admin.IsOperator(caller) {
		panic("owner, admin or operator required")
	}
	if err := ledger.Burn(grc721.TokenID(strconv.FormatUint(id, 10))); err != nil {
		panic(err.Error())
	}
}

func TransferFrom(cur realm, from, to address, id uint64) {
	assertMutationCaller(0, cur)
	if err := ledger.CallerTeller().TransferFrom(0, cur, from, to, grc721.TokenID(strconv.FormatUint(id, 10))); err != nil {
		panic(err.Error())
	}
}

func Approve(cur realm, operator address, id uint64) {
	accesscontrol.MustGetUserCaller(0, cur)
	assertNoCoins()
	if err := ledger.CallerTeller().Approve(0, cur, operator, grc721.TokenID(strconv.FormatUint(id, 10))); err != nil {
		panic(err.Error())
	}
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	accesscontrol.MustGetUserCaller(0, cur)
	assertNoCoins()
	if err := ledger.CallerTeller().SetApprovalForAll(0, cur, operator, approved); err != nil {
		panic(err.Error())
	}
}

func SetURITemplate(cur realm, template string) {
	assertAdmin(0, cur)
	if len(template) > 2048 || (template != "" && !strings.Contains(template, definitionIDPlaceholder)) {
		panic("invalid equipment URI template")
	}
	uriTemplate = template
	chain.Emit("SetURITemplate", "template", template)
}

func SetMetadata(cur realm, id uint64, data string) {
	assertIssuer(0, cur)
	assertData(data)
	setAttribute(id, "data", data)
	chain.Emit("SetMetadata", "tokenId", strconv.FormatUint(id, 10))
}

func setAttribute(id uint64, name, value string) {
	tid := grc721.TokenID(strconv.FormatUint(id, 10))
	record, err := tokenMetadata.TokenMetadata(tid)
	if err != nil {
		panic("equipment not found")
	}
	attrs := append([]metadata.Trait{}, record.Attributes...)
	i := 0
	for i < len(attrs) && attrs[i].TraitType != name {
		i++
	}
	if i < len(attrs) {
		attrs[i].Value = value
	} else {
		attrs = append(attrs, metadata.Trait{TraitType: name, Value: value})
	}
	record.Attributes = attrs
	if err := metadataLedger.SetTokenMetadata(tid, record); err != nil {
		panic(err.Error())
	}
}
