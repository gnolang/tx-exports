package shop

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Native GNOT and registered GRC20s share the same price format.
const nativeCurrency = "gnot"

var equipmentPrices = make(map[string]*avl.Tree)

type Page struct {
	Total int
	Rows  []map[string]string
}

func priceTable(currency, kind string, create bool) *avl.Tree {
	if currency != nativeCurrency && !listed.Has(currency) {
		panic("unsupported shop token")
	}
	if kind != "equipment" {
		panic("invalid product kind")
	}
	table := equipmentPrices[currency]
	if create && table == nil {
		table = avl.NewTree()
		equipmentPrices[currency] = table
	}
	return table
}

func priceKey(id uint32) string {
	s := strconv.FormatUint(uint64(id), 10)
	return "0000000000"[len(s):] + s
}

func GetPrice(currency, kind string, definitionID uint32) int64 {
	table := priceTable(currency, kind, false)
	if table == nil {
		return 0
	}
	if v := table.Get(priceKey(definitionID)); v != nil {
		return v.(int64)
	}
	return 0
}

func ListPrices(currency, kind string, offset, limit int) Page {
	table := priceTable(currency, kind, false)
	if offset < 0 || limit < 1 || limit > 100 {
		panic("invalid price list range")
	}
	if table == nil {
		return Page{Rows: []map[string]string{}}
	}
	result := Page{Total: table.Size(), Rows: []map[string]string{}}
	if offset < result.Total {
		table.IterateByOffset(offset, limit, func(key string, v any) bool {
			id := strings.TrimLeft(key, "0")
			if id == "" {
				id = "0"
			}
			result.Rows = append(result.Rows, map[string]string{
				"definitionId": id,
				"unitPrice":    strconv.FormatInt(v.(int64), 10),
			})
			return false
		})
	}
	return result
}

func SetPrice(cur realm, currency, kind string, definitionID uint32, unitPrice int64) {
	assertAdmin(0, cur)
	setPrice(priceTable(currency, kind, true), kind, definitionID, currency, unitPrice)
}

func setPrice(table *avl.Tree, kind string, id uint32, currency string, unitPrice int64) {
	if unitPrice < 0 {
		panic("negative price")
	}
	if unitPrice == 0 {
		table.Remove(priceKey(id))
	} else {
		table.Set(priceKey(id), unitPrice)
	}
	chain.Emit("SetPrice", "kind", kind, "definitionId", strconv.FormatUint(uint64(id), 10), "currency", currency, "unitPrice", strconv.FormatInt(unitPrice, 10))
}

func SetPricesBatch(cur realm, currency, kind, rows string) {
	assertAdmin(0, cur)
	table := priceTable(currency, kind, true)
	type entry struct {
		id        uint32
		unitPrice int64
	}
	if len(rows) > 3200 {
		panic("batch exceeds size limit")
	}
	var entries []entry
	seen := map[uint32]bool{}
	for {
		if len(entries) >= 100 {
			panic("batch exceeds 100")
		}
		row, rest, more := strings.Cut(rows, "|")
		idText, amountText, found := strings.Cut(row, ":")
		id, errID := strconv.ParseUint(idText, 10, 32)
		amount, errAmount := strconv.ParseUint(amountText, 10, 63)
		if !found || errID != nil || errAmount != nil {
			panic("invalid price row")
		}
		if seen[uint32(id)] {
			panic("duplicate definition id")
		}
		seen[uint32(id)] = true
		entries = append(entries, entry{uint32(id), int64(amount)})
		if !more {
			break
		}
		rows = rest
	}
	for _, e := range entries {
		setPrice(table, kind, e.id, currency, e.unitPrice)
	}
}

func ClearPrices(cur realm) {
	assertAdmin(0, cur)
	equipmentPrices = make(map[string]*avl.Tree)
	chain.Emit("ClearPrices")
}
