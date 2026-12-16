package almanactypes

import (
	"strconv"
	"strings"
)

// Key namespaces of the single top-level AVL tree of r/almanac. One tree
// holds every key; values are stored as `any` and type-asserted by the
// realm. Keys are built only by the helpers below so that lexical order
// matches numeric order everywhere.
const (
	// PrefixSeries: M/<series> -> Series value.
	PrefixSeries = "M/"
	// PrefixReading: J/<id19> -> Reading value.
	PrefixReading = "J/"
	// PrefixOriginal: O/<series>/<time19> -> original reading ID (int64).
	PrefixOriginal = "O/"
	// PrefixCorrection: C/<series>/<time19>/<id19> -> correction reading ID
	// (int64). Originals never enter this namespace.
	PrefixCorrection = "C/"
	// PrefixOrdinal: S/<series>/<ordinal19> -> reading ID in per-series
	// write order, for the bounded journal page.
	PrefixOrdinal = "S/"
)

// padLen is the width of every zero-padded decimal component. 19 digits
// keep lexical order equal to numeric order for all timestamps and IDs
// Almanac allocates.
const padLen = 19

// Pad19 renders n as a 19-digit zero-padded decimal string. n must be
// non-negative; padding negative numbers would break the lexical-order
// guarantee, so it panics instead.
func Pad19(n int64) string {
	if n < 0 {
		panic("almanactypes: Pad19: negative value")
	}
	s := strconv.FormatInt(n, 10)
	for len(s) < padLen {
		s = "0" + s
	}
	return s
}

// KeySeries returns the M key holding a series record.
func KeySeries(series string) string {
	return PrefixSeries + series
}

// KeyReading returns the J key holding a reading record.
func KeyReading(id int64) string {
	return PrefixReading + Pad19(id)
}

// KeyOriginal returns the O key of a first print: insert once, never
// mutate. GetCanonical follows it to J.
func KeyOriginal(series string, obs int64) string {
	return PrefixOriginal + series + "/" + Pad19(obs)
}

// KeyCorrectionPrefix returns the C prefix shared by every correction of
// one first print: C/<series>/<time19>/.
func KeyCorrectionPrefix(series string, obs int64) string {
	return PrefixCorrection + series + "/" + Pad19(obs) + "/"
}

// KeyCorrection returns the C key of one correction.
func KeyCorrection(series string, obs, id int64) string {
	return KeyCorrectionPrefix(series, obs) + Pad19(id)
}

// KeyOrdinal returns the S key of one per-series write-order slot.
func KeyOrdinal(series string, ordinal int64) string {
	return PrefixOrdinal + series + "/" + Pad19(ordinal)
}

// SeriesDirEnd is the exclusive upper bound of all keys under M/. Slugs
// are [a-z0-9-]; "M0" sorts above every "M/<slug>" because '/' (0x2F) is
// below '0' (0x30), and no other namespace starts with "M".
const SeriesDirEnd = "M0"

// OrdinalRange returns the (start, end) bounds of the S keys of one series
// for a reverse traversal: every key with prefix S/<series>/ and nothing
// else, newest ordinal first. 0xFF sorts above every slug byte.
func OrdinalRange(series string) (start, end string) {
	p := PrefixOrdinal + series + "/"
	return p, p + "\xff"
}

// OriginalPrefix returns the O prefix shared by every first print of one
// series.
func OriginalPrefix(series string) string {
	return PrefixOriginal + series + "/"
}

// CorrectionScanRange returns the (start, end) bounds covering every
// correction key of one first print, for counting and replay scans.
func CorrectionScanRange(series string, obs int64) (start, end string) {
	p := KeyCorrectionPrefix(series, obs)
	return p, p + "\xff"
}

// CorrectionCursorRange returns the (start, end) bounds for finding the
// first correction ID strictly greater than afterID: ascending from the
// 19-digit padded cursor key (inclusive; the realm skips a key equal to
// the cursor) up to the exclusive prefix end.
func CorrectionCursorRange(series string, obs, afterID int64) (start, end string) {
	p := KeyCorrectionPrefix(series, obs)
	return p + Pad19(afterID), p + "\xff"
}

// CursorKey returns the C key of the cursor itself, so callers can skip
// it during a cursor scan.
func CursorKey(series string, obs, afterID int64) string {
	return KeyCorrection(series, obs, afterID)
}

// ParseID19 parses a strictly 19-digit zero-padded decimal key component.
// It returns the value and whether the component was well formed. Values
// must fit int64; leading zeros are allowed only as full 19-digit padding.
func ParseID19(s string) (int64, bool) {
	if len(s) != padLen {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		return 0, false
	}
	return n, true
}

// ParsePositiveInt parses a plain positive decimal integer (no padding
// requirement), used for Render query parameters such as the observation
// time on :reading/<series>/<obs>.
func ParsePositiveInt(s string) (int64, bool) {
	if s == "" || len(s) > padLen {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n <= 0 {
		return 0, false
	}
	return n, true
}

// HasPrefix reports whether key begins with prefix. Thin wrapper so realm
// code does not re-implement it.
func HasPrefix(key, prefix string) bool {
	return strings.HasPrefix(key, prefix)
}
