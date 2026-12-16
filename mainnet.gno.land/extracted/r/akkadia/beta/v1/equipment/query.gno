package equipment

import (
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"
)

type Page struct {
	Total int
	Rows  []map[string]string
}

func GetListLimit() int { return 100 }

func GetConfig() map[string]string {
	return map[string]string{"schemaVersion": "1", "listLimit": "100", "packagePath": "gno.land/r/akkadia/beta/v1/equipment"}
}

func Name() string { return token.GetName() }

func Symbol() string { return token.GetSymbol() }

func CollectionID() string { return token.ID() }

func TotalSupply() int64 { return token.TotalSupply() }

func GetLatestTokenID() uint64 { return latestTokenID }

func BalanceOf(owner address) int64 {
	count, err := token.BalanceOf(owner)
	if err != nil {
		panic(err.Error())
	}
	return count
}

func OwnerOf(id uint64) address {
	owner, err := token.OwnerOf(grc721.TokenID(strconv.FormatUint(id, 10)))
	if err != nil {
		panic(err.Error())
	}
	return owner
}

func Has(id uint64) bool {
	_, err := token.OwnerOf(grc721.TokenID(strconv.FormatUint(id, 10)))
	return err == nil
}

func GetApproved(id uint64) address {
	approved, err := token.GetApproved(grc721.TokenID(strconv.FormatUint(id, 10)))
	if err == grc721.ErrTokenIdNotApproved {
		return address("")
	}
	if err != nil {
		panic(err.Error())
	}
	return approved
}

func IsApprovedForAll(owner, operator address) bool { return token.IsApprovedForAll(owner, operator) }

func TokenURI(tokenID string) string {
	id, err := strconv.ParseUint(tokenID, 10, 64)
	if err != nil {
		panic("invalid equipment token id")
	}
	return strings.ReplaceAll(uriTemplate, definitionIDPlaceholder, GetMetadata(id)["definitionId"])
}

func GetMetadata(id uint64) map[string]string {
	record, err := tokenMetadata.TokenMetadata(grc721.TokenID(strconv.FormatUint(id, 10)))
	if err != nil {
		panic("equipment not found")
	}
	result := map[string]string{}
	for _, trait := range record.Attributes {
		result[trait.TraitType] = trait.Value
	}
	return result
}

func equipmentRow(id uint64) map[string]string {
	if !Has(id) {
		return map[string]string{"tokenId": strconv.FormatUint(id, 10), "exists": "false"}
	}
	result := GetMetadata(id)
	owner := OwnerOf(id)
	result["tokenId"] = strconv.FormatUint(id, 10)
	result["exists"] = "true"
	result["owner"] = owner.String()
	return result
}

func ListByIDs(tokenIDsCSV string) Page {
	if len(tokenIDsCSV) > 2100 {
		panic("batch exceeds size limit")
	}
	result := []map[string]string{}
	start := 0
	for end := 0; end <= len(tokenIDsCSV); end++ {
		if end < len(tokenIDsCSV) && tokenIDsCSV[end] != ',' {
			continue
		}
		if len(result) >= 100 {
			panic("batch exceeds 100")
		}
		id, err := strconv.ParseUint(tokenIDsCSV[start:end], 10, 64)
		if err != nil {
			panic("invalid token id")
		}
		result = append(result, equipmentRow(id))
		start = end + 1
	}
	return Page{Total: len(result), Rows: result}
}
