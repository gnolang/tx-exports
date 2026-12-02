// Package vietboard is an on-chain board of the prices people in Vietnam
// check every day: SJC/PNJ gold, world gold converted to VND, bank USD/EUR
// exchange rates, Petrolimex fuel prices and bank deposit rates.
//
// Data is pushed by allow-listed publishers (an off-chain feeder that reads
// public sources through Apify actors). Every realm on gno.land can read it
// with plain function calls (Latest, ValueAt, History, ...), and gnoweb
// renders it as a dashboard with on-chain SVG charts.
package vietboard

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// MaxPoints is how many points each series keeps on-chain. Older points
// are dropped (their sequence numbers stay valid, ValueAt just reports
// them as gone), which keeps storage bounded.
const MaxPoints = 180

// Point is one observation of a series.
type Point struct {
	Value  int64 // fixed point, see Series.Decimals
	At     int64 // unix seconds, when the value was observed at the source
	Height int64 // block height when it was published
}

// Series is one tracked number, e.g. "gold.sjc.bar.sell".
type Series struct {
	Key      string
	Category string // gold | fx | fuel | rates
	Label    string // English label
	LabelVi  string // Vietnamese label
	Unit     string // e.g. "VND/lượng", "VND", "%/yr"
	Source   string // e.g. "SJC", "Vietcombank"
	Decimals int    // fixed-point decimals of Value
	Seq      int    // number of points ever published
	Points   []Point
}

var (
	admin      = address("g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh")
	publishers = avl.NewTree() // address string -> bool
	series     = avl.NewTree() // key -> *Series
	order      []string        // keys in definition order

	lastPublishAt     int64 // block time (unix) of the last publish
	lastPublishHeight int64
	totalPoints       int
)

// Categories in display order.
var Categories = []string{"gold", "fx", "fuel", "rates"}

func init() {
	publishers.Set(admin.String(), true)
}

func isPublisher(addr address) bool {
	return publishers.Has(addr.String())
}

func assertPublisher(addr address) {
	if !isPublisher(addr) {
		panic("vietboard: caller is not a publisher")
	}
}

func assertAdmin(addr address) {
	if addr != admin {
		panic("vietboard: caller is not the admin")
	}
}

// validKey accepts lowercase ascii letters, digits, '.', '-' and '_'.
func validKey(k string) bool {
	if len(k) == 0 || len(k) > 48 {
		return false
	}
	for i := 0; i < len(k); i++ {
		c := k[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_'
		if !ok {
			return false
		}
	}
	return true
}

func validCategory(c string) bool {
	for _, x := range Categories {
		if x == c {
			return true
		}
	}
	return false
}

func getSeries(key string) *Series {
	v := series.Get(key)
	if v == nil {
		return nil
	}
	return v.(*Series)
}

// ---------------------------------------------------------------------------
// Admin

// AddPublisher allows addr to define series and publish points.
func AddPublisher(cur realm, addr address) {
	assertAdmin(cur.Previous().Address())
	if !addr.IsValid() {
		panic("vietboard: invalid address")
	}
	publishers.Set(addr.String(), true)
	chain.Emit("PublisherAdded", "addr", addr.String())
}

// RemovePublisher revokes addr. The admin cannot remove itself.
func RemovePublisher(cur realm, addr address) {
	assertAdmin(cur.Previous().Address())
	if addr == admin {
		panic("vietboard: cannot remove the admin")
	}
	publishers.Remove(addr.String())
	chain.Emit("PublisherRemoved", "addr", addr.String())
}

// TransferAdmin hands the admin role to a new address.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur.Previous().Address())
	if !newAdmin.IsValid() {
		panic("vietboard: invalid address")
	}
	admin = newAdmin
	publishers.Set(newAdmin.String(), true)
	chain.Emit("AdminTransferred", "to", newAdmin.String())
}

// ---------------------------------------------------------------------------
// Publishing

// Define creates or updates the metadata of series. spec holds one series
// per line, fields separated by '|':
//
//	key|category|decimals|unit|label|labelVi|source
//
// Re-defining an existing key updates its labels; decimals cannot change
// once points exist. Returns the number of lines applied.
func Define(cur realm, spec string) int {
	assertPublisher(cur.Previous().Address())
	n := 0
	for _, line := range strings.Split(spec, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		f := strings.Split(line, "|")
		if len(f) != 7 {
			panic("vietboard: define line needs 7 fields: " + line)
		}
		key, cat := f[0], f[1]
		if !validKey(key) {
			panic("vietboard: invalid key " + strconv.Quote(key))
		}
		if !validCategory(cat) {
			panic("vietboard: invalid category " + strconv.Quote(cat))
		}
		dec, err := strconv.Atoi(f[2])
		if err != nil || dec < 0 || dec > 6 {
			panic("vietboard: invalid decimals for " + key)
		}
		for _, s := range f[3:] {
			if len(s) > 80 {
				panic("vietboard: field too long for " + key)
			}
		}
		s := getSeries(key)
		if s == nil {
			s = &Series{Key: key}
			series.Set(key, s)
			order = append(order, key)
		} else if s.Seq > 0 && s.Decimals != dec {
			panic("vietboard: cannot change decimals of " + key)
		}
		s.Category = cat
		s.Decimals = dec
		s.Unit = f[3]
		s.Label = f[4]
		s.LabelVi = f[5]
		s.Source = f[6]
		n++
	}
	chain.Emit("Defined", "count", strconv.Itoa(n))
	return n
}

// Publish appends points. batch holds one point per line:
//
//	key=value@unixSeconds
//
// value is a fixed-point integer using the series' Decimals. A point whose
// time is not newer than the series' latest point is skipped (so re-running
// the feeder is harmless). Returns "accepted/skipped".
func Publish(cur realm, batch string) string {
	assertPublisher(cur.Previous().Address())
	now := time.Now().Unix()
	height := currentHeight()
	accepted, skipped := 0, 0
	var touched []*Series
	for _, line := range strings.Split(batch, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		eq := strings.Index(line, "=")
		at := strings.LastIndex(line, "@")
		if eq <= 0 || at <= eq+1 {
			panic("vietboard: bad point line " + strconv.Quote(line))
		}
		key := line[:eq]
		s := getSeries(key)
		if s == nil {
			panic("vietboard: unknown series " + strconv.Quote(key))
		}
		val, err := strconv.ParseInt(line[eq+1:at], 10, 64)
		if err != nil || val <= 0 {
			panic("vietboard: bad value for " + key)
		}
		ts, err := strconv.ParseInt(line[at+1:], 10, 64)
		if err != nil || ts <= 0 {
			panic("vietboard: bad time for " + key)
		}
		if ts > now+3600 {
			panic("vietboard: point is in the future for " + key)
		}
		if n := len(s.Points); n > 0 && ts <= s.Points[n-1].At {
			skipped++
			continue
		}
		s.Points = append(s.Points, Point{Value: val, At: ts, Height: height})
		s.Seq++
		accepted++
		if len(s.Points) > MaxPoints {
			touched = append(touched, s)
		}
	}
	for _, s := range touched {
		if len(s.Points) > MaxPoints {
			// copy so the dropped prefix is not kept alive in storage
			kept := make([]Point, MaxPoints)
			copy(kept, s.Points[len(s.Points)-MaxPoints:])
			s.Points = kept
		}
	}
	if accepted > 0 {
		lastPublishAt = now
		lastPublishHeight = height
		totalPoints += accepted
	}
	chain.Emit("Published", "accepted", strconv.Itoa(accepted), "skipped", strconv.Itoa(skipped))
	return strconv.Itoa(accepted) + "/" + strconv.Itoa(skipped)
}
