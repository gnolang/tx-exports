package oracle

import (
	"strconv"
	"strings"
	"time"
)

type priceEntry struct {
	price     uint64
	updatedAt int64
}

var prices = make(map[string]priceEntry)

// SetPrice stores a manual price (scaled integer in GNOT) for a token.
// Phase 1 bare realm: access control is added in Phase 2.
func SetPrice(cur realm, token string, price uint64) {
	key := normalizeToken(token)
	if key == "" {
		panic("oracle: empty token")
	}
	if price == 0 {
		panic("oracle: zero price")
	}

	prices[key] = priceEntry{
		price:     price,
		updatedAt: time.Now().Unix(),
	}
}

// PriceGNOT returns the latest stored price (scaled integer), its unix
// timestamp (updatedAt), and whether a valid price exists (ok).
func PriceGNOT(token string) (uint64, int64, bool) {
	key := normalizeToken(token)
	entry, ok := prices[key]
	if !ok {
		return 0, 0, false
	}
	return entry.price, entry.updatedAt, true
}

// Render returns a human-readable summary of stored prices.
func Render(path string) string {
	if len(prices) == 0 {
		return "# GNOT Price Oracle\n\nNo prices recorded yet.\n"
	}

	var b strings.Builder
	b.WriteString("# GNOT Price Oracle\n\n")
	b.WriteString("| Token | Price (GNOT scaled) | UpdatedAt (Unix) |\n")
	b.WriteString("| --- | ---: | ---: |\n")
	for token, entry := range prices {
		b.WriteString("| ")
		b.WriteString(token)
		b.WriteString(" | ")
		b.WriteString(strconv.FormatUint(entry.price, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(entry.updatedAt, 10))
		b.WriteString(" |\n")
	}
	return b.String()
}

func normalizeToken(token string) string {
	return strings.ToUpper(strings.TrimSpace(token))
}
