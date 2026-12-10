// Package feed is Closeline's price log on Gno.land: a public record of every price
// the reporter saw, kept so that markets can be settled from it by anyone.
//
// The reporter (a bot) reads prices off-chain from Pyth, Kraken and Jupiter and posts
// them here in batches. The realm checks each price as it lands:
//
//   - its own publish time is at most MaxLagSecs old and not in the future,
//     measured against the block time;
//   - it is newer than the last price kept for that asset (no back-filling);
//   - its uncertainty band is inside the asset's limit.
//
// Because a price can only land within MaxLagSecs of its publish time, the set of
// prices inside any window is final MaxLagSecs after the window ends. Settlement
// waits longer than that, so nobody can add or move a price once a window can be
// settled.
//
// Prices are stored packed, 15 bytes each, in one chunk per asset per six hours, to
// keep the storage deposit small. Other realms can read them with Latest and Samples.
package feed

import (
	"chain"
	"encoding/binary"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Admin manages assets and reporters. It cannot change or remove a kept price.
const Admin address = "g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7"

const (
	MaxLagSecs  = 60 // a price must land within this many seconds of its publish time
	MaxLeadSecs = 30 // allowed clock difference for prices "from the future"
	recLen      = 15 // packed record: publishTime u32 | priceE8 i64 | confPpm u16 | source u8
	chunkSecs   = 6 * 3600
	hourSecs    = 3600
)

// Sources, by the code a record stores.
var sourceNames = []string{
	"",
	"Pyth (on-chain feed on Solana)",
	"Pyth Pro",
	"Kraken ticker",
	"Jupiter price API",
	"Nasdaq last sale",
}

// SourceName is the plain name of a source code.
func SourceName(code int) string {
	if code <= 0 || code >= len(sourceNames) {
		return "unknown"
	}
	return sourceNames[code]
}

// Sample is one kept price. PriceE8 is the price times 1e8. ConfPpm is the source's
// uncertainty band as parts per million of the price (0 when the source gives none).
type Sample struct {
	PublishTime int64
	PriceE8     int64
	ConfPpm     int64
	Source      int
}

// Asset is a priced thing, such as BTC or gold.
type Asset struct {
	ID         string
	Name       string
	MaxConfPpm int64 // widest band accepted (2000 = 0.2%)
	Last       Sample
	Kept       int64 // prices kept so far
}

var (
	assets    = avl.NewTree() // id -> *Asset
	reporters = avl.NewTree() // address -> bool
	logs      = avl.NewTree() // id -> *avl.Tree (chunk key -> *chunk)
)

type chunk struct {
	data []byte
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != Admin {
		panic("feed: only the admin can do this")
	}
}

// AddAsset lists an asset or updates its name and band limit.
func AddAsset(cur realm, id, name string, maxConfPpm int64) {
	assertAdmin(cur)
	if id == "" || strings.ContainsAny(id, "|;, ") {
		panic("feed: bad asset id")
	}
	if v, ok := assets.Get(id).(*Asset); ok && v != nil {
		v.Name = name
		v.MaxConfPpm = maxConfPpm
		return
	}
	assets.Set(id, &Asset{ID: id, Name: name, MaxConfPpm: maxConfPpm})
	logs.Set(id, avl.NewTree())
}

// SetReporter allows or stops an address posting prices.
func SetReporter(cur realm, addr address, allowed bool) {
	assertAdmin(cur)
	if allowed {
		reporters.Set(addr.String(), true)
	} else {
		reporters.Remove(addr.String())
	}
}

// IsReporter reports whether addr may post prices.
func IsReporter(addr address) bool { return reporters.Has(addr.String()) }

// Post adds a batch of prices. Each entry is "ASSET|priceE8|confE8|publishTime|source",
// entries separated by ";". An entry that fails a check is skipped (the rest still
// count) and the reply says why, so one stale source can't block the others.
func Post(cur realm, batch string) string {
	if !IsReporter(cur.Previous().Address()) {
		panic("feed: not a reporter")
	}
	now := time.Now().Unix()
	kept := 0
	var skipped []string
	for _, entry := range strings.Split(batch, ";") {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		if why := postOne(entry, now); why != "" {
			skipped = append(skipped, why)
		} else {
			kept++
		}
	}
	out := ufmt.Sprintf("kept %d", kept)
	if len(skipped) > 0 {
		out += "; skipped " + strings.Join(skipped, ", ")
	}
	chain.Emit("Prices", "kept", strconv.Itoa(kept), "skipped", strconv.Itoa(len(skipped)))
	return out
}

func postOne(entry string, now int64) string {
	f := strings.Split(entry, "|")
	if len(f) != 5 {
		return "a malformed entry"
	}
	a, ok := assets.Get(f[0]).(*Asset)
	if !ok || a == nil {
		return f[0] + " (not listed)"
	}
	price, err1 := strconv.ParseInt(f[1], 10, 64)
	conf, err2 := strconv.ParseInt(f[2], 10, 64)
	pub, err3 := strconv.ParseInt(f[3], 10, 64)
	src, err4 := strconv.Atoi(f[4])
	if err1 != nil || err2 != nil || err3 != nil || err4 != nil {
		return a.ID + " (bad number)"
	}
	if price <= 0 || conf < 0 || src <= 0 || src >= len(sourceNames) {
		return a.ID + " (bad value)"
	}
	if pub > now+MaxLeadSecs {
		return a.ID + " (from the future)"
	}
	if pub < now-MaxLagSecs {
		return ufmt.Sprintf("%s (%ds old)", a.ID, now-pub)
	}
	if pub <= a.Last.PublishTime {
		return a.ID + " (not newer than the last price)"
	}
	// conf / price in parts per million, without overflow for any int64 price.
	ppm := int64(float64(conf) / float64(price) * 1e6)
	if ppm > a.MaxConfPpm {
		return ufmt.Sprintf("%s (band %d ppm is wider than %d)", a.ID, ppm, a.MaxConfPpm)
	}
	if ppm > 65535 {
		ppm = 65535
	}
	s := Sample{PublishTime: pub, PriceE8: price, ConfPpm: ppm, Source: src}
	appendSample(a.ID, s)
	a.Last = s
	a.Kept++
	return ""
}

func chunkKey(t int64) string {
	k := strconv.FormatInt(t/chunkSecs, 10)
	for len(k) < 10 {
		k = "0" + k
	}
	return k
}

func appendSample(id string, s Sample) {
	tree := logs.Get(id).(*avl.Tree)
	key := chunkKey(s.PublishTime)
	c, ok := tree.Get(key).(*chunk)
	if !ok || c == nil {
		c = &chunk{}
		tree.Set(key, c)
	}
	var rec [recLen]byte
	binary.BigEndian.PutUint32(rec[0:4], uint32(s.PublishTime))
	binary.BigEndian.PutUint64(rec[4:12], uint64(s.PriceE8))
	binary.BigEndian.PutUint16(rec[12:14], uint16(s.ConfPpm))
	rec[14] = byte(s.Source)
	c.data = append(c.data, rec[:]...)
}

func decode(b []byte) Sample {
	return Sample{
		PublishTime: int64(binary.BigEndian.Uint32(b[0:4])),
		PriceE8:     int64(binary.BigEndian.Uint64(b[4:12])),
		ConfPpm:     int64(binary.BigEndian.Uint16(b[12:14])),
		Source:      int(b[14]),
	}
}

// Samples returns every kept price of an asset published in [from, to], oldest first.
func Samples(id string, from, to int64) []Sample {
	var out []Sample
	v, ok := logs.Get(id).(*avl.Tree)
	if !ok || v == nil || to < from {
		return out
	}
	v.Iterate(chunkKey(from), chunkKey(to+chunkSecs), func(_ string, val any) bool {
		c := val.(*chunk)
		for i := 0; i+recLen <= len(c.data); i += recLen {
			s := decode(c.data[i : i+recLen])
			if s.PublishTime >= from && s.PublishTime <= to {
				out = append(out, s)
			}
		}
		return false
	})
	return out
}

// Latest is the newest kept price of an asset.
func Latest(id string) (Sample, bool) {
	a, ok := assets.Get(id).(*Asset)
	if !ok || a == nil || a.Kept == 0 {
		return Sample{}, false
	}
	return a.Last, true
}

// AssetName is the display name of a listed asset ("" if unknown).
func AssetName(id string) string {
	a, ok := assets.Get(id).(*Asset)
	if !ok || a == nil {
		return ""
	}
	return a.Name
}

// Listed reports whether an asset is listed.
func Listed(id string) bool { return assets.Has(id) }

// Prune frees the storage of chunks that ended before `beforeTime`, for one asset.
// Admin only, and only for hours more than two weeks old, so it can never touch a
// window a market might still settle on.
func Prune(cur realm, id string, beforeTime int64) int {
	assertAdmin(cur)
	if beforeTime > time.Now().Unix()-14*24*hourSecs {
		panic("feed: only prices older than two weeks can be pruned")
	}
	tree, ok := logs.Get(id).(*avl.Tree)
	if !ok || tree == nil {
		return 0
	}
	var keys []string
	tree.Iterate("", chunkKey(beforeTime), func(k string, _ any) bool {
		keys = append(keys, k)
		return false
	})
	for _, k := range keys {
		tree.Remove(k)
	}
	return len(keys)
}
