package oracle

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

type report struct {
	price     uint64
	updatedAt int64
}

const (
	defaultQuorum          = 2
	defaultMaxAge          = 300  // 5 minutes in seconds
	defaultMaxDeviationBps = 1000 // 10% (1000 / 10000)
	bpsDenominator         = 10000
)

var (
	admin           address
	quorum          int
	maxAge          int64
	maxDeviationBps uint64
	paused          bool
	reporters       = make(map[address]bool)
	reports         = make(map[string]map[address]report)
)

func init() {
	admin = unsafe.OriginCaller()
	quorum = defaultQuorum
	maxAge = defaultMaxAge
	maxDeviationBps = defaultMaxDeviationBps
}

// --- Admin functions (admin key kept separate from reporter keys) ---

// AddReporter adds an address to the reporter allowlist. Admin only.
func AddReporter(cur realm, reporter address) {
	assertAdmin(cur)
	if !reporter.IsValid() {
		panic("oracle: invalid reporter address")
	}
	reporters[reporter] = true
}

// RemoveReporter removes an address from the reporter allowlist. Admin only.
func RemoveReporter(cur realm, reporter address) {
	assertAdmin(cur)
	delete(reporters, reporter)
}

// TransferAdmin transfers admin control to a new address. Admin only.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic("oracle: invalid admin address")
	}
	admin = newAdmin
}

// SetQuorum sets the minimum number of fresh allowlisted reports required. Admin only.
func SetQuorum(cur realm, q int) {
	assertAdmin(cur)
	if q < 1 {
		panic("oracle: quorum must be >= 1")
	}
	quorum = q
}

// SetMaxAge sets the maximum report age in seconds before a report is considered stale. Admin only.
func SetMaxAge(cur realm, seconds int64) {
	assertAdmin(cur)
	if seconds <= 0 {
		panic("oracle: maxAge must be > 0")
	}
	maxAge = seconds
}

// SetMaxDeviationBps sets the maximum allowed single-update deviation in basis points (1..10000). Admin only.
func SetMaxDeviationBps(cur realm, bps uint64) {
	assertAdmin(cur)
	if bps == 0 || bps > bpsDenominator {
		panic("oracle: maxDeviationBps must be in 1..10000")
	}
	maxDeviationBps = bps
}

// Pause halts price reads (PriceGNOT returns ok=false) and blocks new posts. Admin only.
func Pause(cur realm) {
	assertAdmin(cur)
	paused = true
}

// Unpause resumes normal price reads and reporting. Admin only.
func Unpause(cur realm) {
	assertAdmin(cur)
	paused = false
}

// ResetToken clears stored reports for a token so reporters can immediately
// bootstrap a new price level after an extreme (>maxDeviationBps) market move. Admin only.
func ResetToken(cur realm, token string) {
	assertAdmin(cur)
	key := normalizeToken(token)
	if key == "" {
		panic("oracle: empty token")
	}
	delete(reports, key)
}

// --- Reporter functions ---

// PostPrice records a price report (scaled integer in GNOT) from an allowlisted reporter.
func PostPrice(cur realm, token string, price uint64) {
	if paused {
		panic("oracle: paused")
	}
	caller := cur.Previous().Address()
	if !reporters[caller] {
		panic("oracle: caller is not an allowlisted reporter")
	}
	key := normalizeToken(token)
	if key == "" {
		panic("oracle: empty token")
	}
	if price == 0 {
		panic("oracle: zero price")
	}

	if curMedian, _, hasMedian := PriceGNOT(key); hasMedian {
		if !withinDeviation(price, curMedian, maxDeviationBps) {
			panic("oracle: price deviation exceeds bound")
		}
	}

	tokenReports, ok := reports[key]
	if !ok {
		tokenReports = make(map[address]report)
		reports[key] = tokenReports
	}
	tokenReports[caller] = report{
		price:     price,
		updatedAt: time.Now().Unix(),
	}
}

// --- Consumer read functions ---

// PriceGNOT returns the median of fresh allowlisted reporter prices (scaled integer),
// the oldest fresh report unix timestamp (updatedAt) among the reports feeding the median,
// and whether quorum is met (ok). Returning the oldest fresh timestamp prevents one chatty
// reporter from masking silent/aging reporters. Returns (0, 0, false) when paused or below quorum.
func PriceGNOT(token string) (uint64, int64, bool) {
	price, oldestUpdatedAt, _, _, ok := PriceGNOTDetails(token)
	return price, oldestUpdatedAt, ok
}

// PriceGNOTDetails returns the median price, oldest fresh report timestamp,
// latest fresh report timestamp, count of fresh reports, and ok.
func PriceGNOTDetails(token string) (uint64, int64, int64, int, bool) {
	if paused {
		return 0, 0, 0, 0, false
	}
	key := normalizeToken(token)
	tokenReports, ok := reports[key]
	if !ok {
		return 0, 0, 0, 0, false
	}

	now := time.Now().Unix()
	validPrices := make([]uint64, 0, len(tokenReports))
	var oldestUpdatedAt int64
	var latestUpdatedAt int64

	for addr, rep := range tokenReports {
		if !reporters[addr] {
			continue
		}
		if rep.updatedAt > now || now-rep.updatedAt > maxAge {
			continue
		}
		validPrices = append(validPrices, rep.price)
		if oldestUpdatedAt == 0 || rep.updatedAt < oldestUpdatedAt {
			oldestUpdatedAt = rep.updatedAt
		}
		if rep.updatedAt > latestUpdatedAt {
			latestUpdatedAt = rep.updatedAt
		}
	}

	if len(validPrices) < quorum {
		return 0, 0, 0, len(validPrices), false
	}

	return medianUint64(validPrices), oldestUpdatedAt, latestUpdatedAt, len(validPrices), true
}

// --- View helpers ---

func Admin() address              { return admin }
func IsReporter(a address) bool   { return reporters[a] }
func Quorum() int                 { return quorum }
func MaxAge() int64               { return maxAge }
func MaxDeviationBps() uint64     { return maxDeviationBps }
func Paused() bool                { return paused }

// Render returns a human-readable summary of the oracle configuration and current prices.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# GNOT Price Oracle\n\n")
	b.WriteString("- Admin: `" + admin.String() + "`\n")
	b.WriteString("- Paused: " + strconv.FormatBool(paused) + "\n")
	b.WriteString("- Quorum: " + strconv.Itoa(quorum) + "\n")
	b.WriteString("- MaxAge: " + strconv.FormatInt(maxAge, 10) + "s\n")
	b.WriteString("- MaxDeviationBps: " + strconv.FormatUint(maxDeviationBps, 10) + "\n\n")

	if len(reports) == 0 {
		b.WriteString("No prices recorded yet.\n")
		return b.String()
	}

	b.WriteString("| Token | Median Price (GNOT scaled) | UpdatedAt (Unix) | Status |\n")
	b.WriteString("| --- | ---: | ---: | --- |\n")
	for token := range reports {
		price, updatedAt, ok := PriceGNOT(token)
		status := "BELOW_QUORUM"
		if ok {
			status = "OK"
		}
		b.WriteString("| ")
		b.WriteString(token)
		b.WriteString(" | ")
		b.WriteString(strconv.FormatUint(price, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(updatedAt, 10))
		b.WriteString(" | ")
		b.WriteString(status)
		b.WriteString(" |\n")
	}
	return b.String()
}

// --- Internal helpers ---

func assertAdmin(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin {
		panic("oracle: caller is not admin")
	}
}

func normalizeToken(token string) string {
	return strings.ToUpper(strings.TrimSpace(token))
}

func withinDeviation(price, median, maxBps uint64) bool {
	var diff uint64
	if price >= median {
		diff = price - median
	} else {
		diff = median - price
	}
	// Avoid uint64 overflow if median is very large.
	maxAllowed := (median / bpsDenominator) * maxBps
	rem := ((median % bpsDenominator) * maxBps) / bpsDenominator
	return diff <= maxAllowed+rem
}

func medianUint64(vals []uint64) uint64 {
	// Insertion sort (small N of reporters).
	for i := 1; i < len(vals); i++ {
		key := vals[i]
		j := i - 1
		for j >= 0 && vals[j] > key {
			vals[j+1] = vals[j]
			j--
		}
		vals[j+1] = key
	}

	n := len(vals)
	mid := n / 2
	if n%2 == 1 {
		return vals[mid]
	}
	// Overflow-safe average of two middle values.
	a, b := vals[mid-1], vals[mid]
	return a + (b-a)/2
}
