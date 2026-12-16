package marketplace

import (
	"sort"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/akkadia/beta/v1/equipment"
)

type listing struct {
	ID           uint64
	Seller       address
	DefinitionID uint32
	TokenID      uint64
	TotalPrice   int64
	ExpiresAt    int64
	AssetHash    string
	Buyer        address
	SoldAt       int64
}

type Page struct {
	Total int
	Rows  []map[string]string
}

type CursorPage struct {
	NextCursor string
	Rows       []map[string]string
}

const soldKeyPrefix = "s"

var (
	latestListingID   uint64
	listings          = avl.NewTree()
	sellerListings    = avl.NewTree()
	equipmentListings = avl.NewTree()
)

func listingKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return "00000000000000000000"[len(s):] + s
}

func (l listing) row() map[string]string {
	row := map[string]string{
		"listingId":    strconv.FormatUint(l.ID, 10),
		"status":       "active",
		"seller":       l.Seller.String(),
		"kind":         "equipment",
		"tokenId":      strconv.FormatUint(l.TokenID, 10),
		"quantity":     "1",
		"definitionId": strconv.FormatUint(uint64(l.DefinitionID), 10),
		"totalPrice":   strconv.FormatInt(l.TotalPrice, 10),
		"expiresAt":    strconv.FormatInt(l.ExpiresAt, 10),
		"assetHash":    l.AssetHash,
	}
	if l.Buyer != "" {
		row["status"] = "sold"
		row["buyer"] = l.Buyer.String()
		row["soldAt"] = strconv.FormatInt(l.SoldAt, 10)
	}
	return row
}

// Each equipment definition groups active listings before sold listings in ID order.
func equipmentPrefix(definitionID uint32) string {
	return strconv.FormatUint(uint64(definitionID), 10) + ":"
}

func addListing(l listing) {
	key := listingKey(l.ID)
	listings.Set(key, l)
	value := sellerListings.Get(l.Seller.String())
	var ids *avl.Tree
	if value == nil {
		ids = avl.NewTree()
		sellerListings.Set(l.Seller.String(), ids)
	} else {
		ids = value.(*avl.Tree)
	}
	ids.Set(key, nil)
	equipmentListings.Set(equipmentPrefix(l.DefinitionID)+key, nil)
}

// Keep the record and index entries until admin cleanup. A sold prefix
// groups them after all active IDs while preserving ID order in each group.
func markListingSold(l listing) {
	key := listingKey(l.ID)
	soldKey := soldKeyPrefix + key
	listings.Remove(key)
	listings.Set(soldKey, l)
	ids := sellerListings.Get(l.Seller.String()).(*avl.Tree)
	ids.Remove(key)
	ids.Set(soldKey, nil)
	prefix := equipmentPrefix(l.DefinitionID)
	equipmentListings.Remove(prefix + key)
	equipmentListings.Set(prefix+soldKey, nil)
}

func removeListing(l listing) {
	key := listingKey(l.ID)
	if l.Buyer != "" {
		key = soldKeyPrefix + key
	}
	listings.Remove(key)
	equipmentListings.Remove(equipmentPrefix(l.DefinitionID) + key)
	ids := sellerListings.Get(l.Seller.String()).(*avl.Tree)
	ids.Remove(key)
	if ids.Size() == 0 {
		sellerListings.Remove(l.Seller.String())
	}
}

func mustGetListing(id uint64) listing {
	key := listingKey(id)
	value := listings.Get(key)
	if value == nil {
		value = listings.Get(soldKeyPrefix + key)
	}
	if value == nil {
		panic("listing not found")
	}
	return value.(listing)
}

func GetListing(listingID uint64) map[string]string {
	return mustGetListing(listingID).row()
}

func ListListings(offset, limit int) Page {
	return listListings(listings, false, offset, limit)
}

func ListEquipmentByDefinition(definitionID uint32, offset, limit int) Page {
	checkListingRange(offset, limit)
	prefix := equipmentPrefix(definitionID)
	start := lowerBound(equipmentListings, prefix)
	end := lowerBound(equipmentListings, prefix+soldKeyPrefix)
	return listRange(equipmentListings, start, end, offset, limit, len(prefix))
}

func ListListingsBySeller(seller address, offset, limit int) Page {
	return listListings(sellerIndex(seller), false, offset, limit)
}

func ListExpiredListingsBySeller(seller address, offset, limit int) Page {
	checkListingRange(offset, limit)
	ids := sellerIndex(seller)
	if ids == nil {
		return Page{Rows: []map[string]string{}}
	}
	now := time.Now().Unix()
	// All listings have the same lifetime. In ascending ID order the expired
	// listings come first, followed by unexpired listings and then sold keys.
	end := sort.Search(ids.Size(), func(i int) bool {
		key, _ := ids.GetByIndex(i)
		return key >= soldKeyPrefix || listings.Get(key).(listing).ExpiresAt > now
	})
	return listRange(ids, 0, end, offset, limit, 0)
}

func sellerIndex(seller address) *avl.Tree {
	ids, _ := sellerListings.Get(seller.String()).(*avl.Tree)
	return ids
}

func ListSoldListings(offset, limit int) Page {
	return listListings(listings, true, offset, limit)
}

// The cursor is the first unexamined ID, so deleting a previous page does not skip listings.
func ListBurnedEquipmentListings(cursor string, scanLimit int) CursorPage {
	if scanLimit < 1 || scanLimit > 100 {
		panic("limit must be between 1 and 100")
	}
	start := ""
	if cursor != "" {
		id, err := strconv.ParseUint(cursor, 10, 64)
		if err != nil || id == 0 || strconv.FormatUint(id, 10) != cursor {
			panic("invalid listing cursor")
		}
		start = listingKey(id)
	}
	page := CursorPage{Rows: []map[string]string{}}
	scanned := 0
	listings.Iterate(start, soldKeyPrefix, func(_ string, value any) bool {
		l := value.(listing)
		if scanned == scanLimit {
			page.NextCursor = strconv.FormatUint(l.ID, 10)
			return true
		}
		scanned++
		if !equipment.Has(l.TokenID) {
			page.Rows = append(page.Rows, l.row())
		}
		return false
	})
	return page
}

// Collect records before removing them so the AVL traversal sees a stable tree.
func firstSoldListings(limit int) []listing {
	var batch []listing
	listings.Iterate(soldKeyPrefix, "", func(_ string, value any) bool {
		batch = append(batch, value.(listing))
		return len(batch) == limit
	})
	return batch
}

func checkListingRange(offset, limit int) {
	if offset < 0 || limit < 1 || limit > 100 {
		panic("invalid listing range")
	}
}

func lowerBound(index *avl.Tree, target string) int {
	return sort.Search(index.Size(), func(i int) bool {
		key, _ := index.GetByIndex(i)
		return key >= target
	})
}

func listListings(index *avl.Tree, sold bool, offset, limit int) Page {
	checkListingRange(offset, limit)
	if index == nil {
		return Page{Rows: []map[string]string{}}
	}
	firstSold := lowerBound(index, soldKeyPrefix)
	if sold {
		return listRange(index, firstSold, index.Size(), offset, limit, 0)
	}
	return listRange(index, 0, firstSold, offset, limit, 0)
}

func listRange(index *avl.Tree, start, end, offset, limit, prefixLen int) Page {
	result := Page{Total: end - start, Rows: []map[string]string{}}
	if offset >= result.Total {
		return result
	}
	if limit > result.Total-offset {
		limit = result.Total - offset
	}
	index.IterateByOffset(start+offset, limit, func(key string, _ any) bool {
		result.Rows = append(result.Rows, listings.Get(key[prefixLen:]).(listing).row())
		return false
	})
	return result
}

func ListBuyableListings(order string, offset, limit int) Page {
	return listBuyable(ListListings, order, offset, limit)
}

func ListBuyableEquipmentByDefinition(definitionID uint32, order string, offset, limit int) Page {
	return listBuyable(func(offset, limit int) Page {
		return ListEquipmentByDefinition(definitionID, offset, limit)
	}, order, offset, limit)
}

func listBuyable(list func(int, int) Page, order string, offset, limit int) Page {
	checkListingRange(offset, limit)
	if order != "oldest" && order != "latest" {
		panic("invalid listing order")
	}
	now := time.Now().Unix()
	oldest := list(0, 1)
	first := 0
	// Every listing expires seven days after registration. In the underlying
	// ID-ordered view, unexpired rows therefore form one contiguous suffix.
	if oldest.Total > 0 && expiresAt(oldest.Rows[0]) <= now {
		first = 1 + sort.Search(oldest.Total-1, func(i int) bool {
			return expiresAt(list(i+1, 1).Rows[0]) > now
		})
	}
	total := oldest.Total - first
	if offset >= total {
		return Page{Total: total, Rows: []map[string]string{}}
	}
	if limit > total-offset {
		limit = total - offset
	}
	start := first + offset
	if order == "latest" {
		start = oldest.Total - offset - limit
	}
	rows := list(start, limit).Rows
	if order == "oldest" {
		return Page{Total: total, Rows: rows}
	}
	latest := make([]map[string]string, len(rows))
	for i, row := range rows {
		latest[len(rows)-1-i] = row
	}
	return Page{Total: total, Rows: latest}
}

func expiresAt(row map[string]string) int64 {
	seconds, err := strconv.ParseInt(row["expiresAt"], 10, 64)
	if err != nil {
		panic("invalid listing expiry")
	}
	return seconds
}
