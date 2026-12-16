package almanactypes

import "strings"

// ValidSlug reports whether s is an admissible series slug: ASCII
// [a-z0-9-], 3-40 bytes, no leading or trailing hyphen. Slugs contain no
// "/", which the charset excludes by construction.
func ValidSlug(s string) bool {
	n := len(s)
	if n < 3 || n > MaxSlugBytes {
		return false
	}
	if s[0] == '-' || s[n-1] == '-' {
		return false
	}
	for i := 0; i < n; i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// ValidSourceSHA reports whether s is exactly 64 lowercase hex characters.
func ValidSourceSHA(s string) bool {
	if len(s) != SourceSHALen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
		if !ok {
			return false
		}
	}
	return true
}

// ValidSourceURL reports whether s is an HTTPS source URL within the
// length cap. Only HTTPS is allowed.
func ValidSourceURL(s string) bool {
	if len(s) <= len("https://") || len(s) > MaxURLBytes {
		return false
	}
	return strings.HasPrefix(s, "https://")
}

// CheckSeriesSpec validates the Register arguments against the series
// rules. It returns "" when the spec is admissible, otherwise a short
// rejection reason. The caller supplies scaled integers; Decimal is the
// only scale: physical = Value / 10^Decimal.
func CheckSeriesSpec(id, title, sourceName, sourceURL, unit string,
	decimal, rangeMin, rangeMax, periodSec, maxAgeSec int64) string {
	if !ValidSlug(id) {
		return "slug must be ASCII [a-z0-9-], 3-40 bytes, no leading/trailing hyphen"
	}
	if title == "" || len(title) > MaxLabelBytes {
		return "title must be 1-80 bytes"
	}
	if sourceName == "" || len(sourceName) > MaxLabelBytes {
		return "source name must be 1-80 bytes"
	}
	if !ValidSourceURL(sourceURL) {
		return "source URL must be https and at most 192 bytes"
	}
	if unit == "" || len(unit) > MaxUnitBytes {
		return "unit must be 1-32 bytes"
	}
	if decimal < 0 || decimal > 6 {
		return "decimal must be within 0..6"
	}
	if rangeMin > rangeMax {
		return "rangeMin must be <= rangeMax"
	}
	if maxAgeSec <= 0 {
		return "maxAgeSec must be > 0"
	}
	if periodSec < 0 {
		return "periodSec must be >= 0"
	}
	return ""
}

// CheckReadingPayload validates a Submit payload against the registered
// series rules before any new write. It returns "" when the payload is
// admissible, otherwise a short rejection reason. Values are scaled
// integers within [rangeMin, rangeMax]; the source reference is a compact
// locator of at most 128 bytes; the source SHA is exactly 64 lowercase hex
// characters.
func CheckReadingPayload(value int64, sourceRef, sourceSHA string, rangeMin, rangeMax int64) string {
	if value < rangeMin || value > rangeMax {
		return "value out of the series admissible range"
	}
	if sourceRef == "" || len(sourceRef) > MaxSourceRefBytes {
		return "source reference must be 1-128 bytes"
	}
	if !ValidSourceSHA(sourceSHA) {
		return "source SHA must be exactly 64 lowercase hex characters"
	}
	return ""
}

// CheckPeriod reports whether obs violates the series sampling period.
// Zero PeriodSec means native observation timestamps and never violates.
func CheckPeriod(obs, periodSec int64) bool {
	return periodSec > 0 && obs%periodSec != 0
}

// RevalidateReading re-checks the scalars a cross-realm consumer received
// from Almanac (value, anchor, recordID) against the pinned series rules.
// r/riverround applies it to the GetCanonical/SettleRead scalars before
// settling; a failure aborts the consumer's transaction. It returns
// (true, "") when the scalars are consistent.
func RevalidateReading(value, anchor, recordID, rangeMin, rangeMax int64) (bool, string) {
	if recordID <= 0 {
		return false, "record ID not positive"
	}
	if anchor <= 0 {
		return false, "anchor height not positive"
	}
	if value < rangeMin || value > rangeMax {
		return false, "value out of the series admissible range"
	}
	return true, ""
}
