// Package oracle is Hearth's price feed: a small, permissioned realm where an
// admin and a set of authorized feeders publish USD prices for assets.
//
// Prices are USD per whole token scaled by 1e8 (lendmath.PriceScale).
// Every update is kept in a short ring buffer so that UIs can draw history,
// and any realm can read the latest price with GetPrice or MustGetFresh.
package oracle

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/ufmt/v0"
)

const historySize = 48

// Admin is the deployer key that bootstraps the feed.
var Admin = ownable.NewWithAddress("g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf")

type Point struct {
	Price     int64
	UpdatedAt int64 // unix seconds (block time)
	Height    int64
}

type Feed struct {
	Key     string
	Latest  Point
	History []Point // ring buffer, oldest first once full
	Updates int64
}

var (
	feeds   = avl.NewTree() // key -> *Feed
	feeders = avl.NewTree() // address string -> bool
)

func isFeeder(addr address) bool {
	return Admin.OwnedBy(addr) || feeders.Has(addr.String())
}

// AddFeeder authorizes addr to publish prices. Admin only.
func AddFeeder(cur realm, addr address) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	if !addr.IsValid() {
		panic("invalid address")
	}
	feeders.Set(addr.String(), true)
	chain.Emit("FeederAdded", "addr", addr.String())
}

// RemoveFeeder revokes addr. Admin only.
func RemoveFeeder(cur realm, addr address) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	feeders.Remove(addr.String())
	chain.Emit("FeederRemoved", "addr", addr.String())
}

// SetPrice publishes one price. Admin or feeder only.
func SetPrice(cur realm, key string, price int64) {
	caller := cur.Previous().Address()
	if !isFeeder(caller) {
		panic("oracle: unauthorized feeder")
	}
	setPrice(key, price)
}

// SetPrices publishes several prices at once, encoded as
// "key1=price1,key2=price2". Admin or feeder only.
func SetPrices(cur realm, data string) {
	caller := cur.Previous().Address()
	if !isFeeder(caller) {
		panic("oracle: unauthorized feeder")
	}
	for _, pair := range strings.Split(data, ",") {
		pair = strings.TrimSpace(pair)
		if pair == "" {
			continue
		}
		kv := strings.SplitN(pair, "=", 2)
		if len(kv) != 2 {
			panic("oracle: malformed pair " + pair)
		}
		p, err := strconv.ParseInt(strings.TrimSpace(kv[1]), 10, 64)
		if err != nil {
			panic("oracle: bad price for " + kv[0])
		}
		setPrice(strings.TrimSpace(kv[0]), p)
	}
}

func setPrice(key string, price int64) {
	if key == "" || len(key) > 128 {
		panic("oracle: bad key")
	}
	if price <= 0 {
		panic("oracle: price must be positive")
	}
	pt := Point{Price: price, UpdatedAt: time.Now().Unix(), Height: runtime.ChainHeight()}
	var f *Feed
	if v := feeds.Get(key); v != nil {
		f = v.(*Feed)
	} else {
		f = &Feed{Key: key}
	}
	f.Latest = pt
	f.Updates++
	f.History = append(f.History, pt)
	if len(f.History) > historySize {
		f.History = f.History[len(f.History)-historySize:]
	}
	feeds.Set(key, f)
	chain.Emit("PriceSet", "key", key, "price", strconv.FormatInt(price, 10))
}

// GetPrice returns the latest price and its unix timestamp. ok is false when
// no price was ever published for key.
func GetPrice(key string) (price int64, updatedAt int64, ok bool) {
	v := feeds.Get(key)
	if v == nil {
		return 0, 0, false
	}
	f := v.(*Feed)
	return f.Latest.Price, f.Latest.UpdatedAt, true
}

// MustGetFresh returns the latest price and panics if it is missing or older
// than maxAgeSeconds (0 disables the staleness check).
func MustGetFresh(key string, maxAgeSeconds int64) int64 {
	p, at, ok := GetPrice(key)
	if !ok {
		panic("oracle: no price for " + key)
	}
	if maxAgeSeconds > 0 && time.Now().Unix()-at > maxAgeSeconds {
		panic("oracle: stale price for " + key)
	}
	return p
}

// HistoryJSON returns the recorded price points for key as a JSON array of
// [unixSeconds, price] pairs.
func HistoryJSON(key string) string {
	v := feeds.Get(key)
	if v == nil {
		return "[]"
	}
	f := v.(*Feed)
	var b strings.Builder
	b.WriteString("[")
	for i, p := range f.History {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("[" + strconv.FormatInt(p.UpdatedAt, 10) + "," + strconv.FormatInt(p.Price, 10) + "]")
	}
	b.WriteString("]")
	return b.String()
}

// FeedsJSON returns every feed's latest point as a JSON object.
func FeedsJSON() string {
	var b strings.Builder
	b.WriteString("{")
	i := 0
	feeds.Iterate("", "", func(k string, v any) bool {
		f := v.(*Feed)
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(k))
		b.WriteString(ufmt.Sprintf(`:{"price":%d,"updatedAt":%d,"updates":%d}`, f.Latest.Price, f.Latest.UpdatedAt, f.Updates))
		i++
		return false
	})
	b.WriteString("}")
	return b.String()
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Hearth price oracle\n\n")
	b.WriteString("USD prices (8 decimals) published by authorized feeders and read by the Hearth lending pool.\n\n")
	b.WriteString("| Asset | Price (USD) | Updated | Updates |\n|---|---:|---|---:|\n")
	feeds.Iterate("", "", func(k string, v any) bool {
		f := v.(*Feed)
		b.WriteString(ufmt.Sprintf("| `%s` | %s | %s | %d |\n",
			shortKey(k), FormatPrice(f.Latest.Price),
			time.Unix(f.Latest.UpdatedAt, 0).UTC().Format("2006-01-02 15:04 UTC"), f.Updates))
		return false
	})
	if feeds.Size() == 0 {
		b.WriteString("| _none yet_ | | | |\n")
	}
	b.WriteString(ufmt.Sprintf("\nFeeders: admin + %d delegated.\n", feeders.Size()))
	return b.String()
}

// FormatPrice renders an 8-decimal price as a dollar string.
func FormatPrice(p int64) string {
	whole := p / 100_000_000
	frac := p % 100_000_000
	fs := strconv.FormatInt(frac+100_000_000, 10)[1:]
	// keep 4 decimals for readability
	return "$" + strconv.FormatInt(whole, 10) + "." + fs[:4]
}

func shortKey(k string) string {
	if i := strings.LastIndex(k, "/"); i >= 0 {
		return k[i+1:]
	}
	return k
}
