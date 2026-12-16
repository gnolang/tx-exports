// Package size gives deterministic ESTIMATES of how many bytes a value adds to
// realm storage, and what that costs in storage deposit.
//
// These are estimates, not measurements. The chain charges for the amino-encoded
// size of every persisted object (value + object metadata), which depends on
// GnoVM internals. The constants below are calibrated against `// Storage:`
// filetest output (see size_filetest.gno and docs/mechanics.md) and every number
// shown to users that comes from this package is labelled "estimated".
package size

import "strconv"

// Calibration constants (bytes), measured on gno master (2026-12) with
// realms/testdata/reclaim_refunds.txtar. Re-measure after GnoVM upgrades.
//
//	one avl node holding a bool:                         1,041 bytes
//	fairbook post (2 avl nodes + 1 record), 11-char text: 3,362 bytes
//	fairbook post, 28-char text:                         3,429 bytes (≈ 4 bytes per text byte)
const (
	// AvlNodeOverhead is one avl.Tree node (key ref, value, height, size, child refs).
	AvlNodeOverhead int64 = 1000
	// ObjectOverhead is one persisted struct object of record size (object id,
	// owner id, hash, ref count, field framing).
	ObjectOverhead int64 = 1290
	// BytesPerStringByte is the measured storage growth per byte of string payload.
	BytesPerStringByte int64 = 4
	// FieldOverhead is per string field framing.
	FieldOverhead int64 = 4
	// NumberSize is the typical encoded size of an int/uint/bool.
	NumberSize int64 = 9
	// TimeSize is a time.Time value. Prefer int64 unix seconds: far cheaper.
	TimeSize int64 = 600
	// AddressSize is a bech32 address string stored as a value.
	AddressSize int64 = 44
)

// DefaultPriceUgnotPerByte is the default vm:p:storage_price (100ugnot per byte).
const DefaultPriceUgnotPerByte int64 = 100

// String estimates a string value.
func String(s string) int64 { return FieldOverhead + BytesPerStringByte*int64(len(s)) }

// Bytes estimates a []byte value.
func Bytes(b []byte) int64 { return FieldOverhead + BytesPerStringByte*int64(len(b)) }

// Of estimates common value shapes. Unknown shapes return ObjectOverhead.
func Of(v any) int64 {
	switch x := v.(type) {
	case nil:
		return 0
	case string:
		return String(x)
	case []byte:
		return Bytes(x)
	case bool, int, int8, int16, int32, int64, uint, uint8, uint16, uint32, uint64:
		return NumberSize
	case address:
		return AddressSize
	case []string:
		n := FieldOverhead
		for _, s := range x {
			n += String(s)
		}
		return n
	case map[string]string:
		n := ObjectOverhead
		for k, s := range x {
			n += String(k) + String(s)
		}
		return n
	case Sizer:
		return x.EstimatedSize()
	}
	return ObjectOverhead
}

// Sizer lets a value report its own estimated size.
type Sizer interface {
	EstimatedSize() int64
}

// AvlEntry estimates one key/value entry stored in an avl.Tree whose value is
// inline (valueBytes). For a pointer value add ObjectOverhead.
func AvlEntry(key string, valueBytes int64) int64 {
	return AvlNodeOverhead + int64(len(key)) + valueBytes
}

// Deposit converts bytes to ugnot at the given price.
func Deposit(bytes, priceUgnotPerByte int64) int64 {
	if bytes <= 0 {
		return 0
	}
	return bytes * priceUgnotPerByte
}

// FormatGNOT formats ugnot as a GNOT string with up to 6 decimals ("0.32 GNOT").
func FormatGNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
		for len(fs) > 0 && fs[len(fs)-1] == '0' {
			fs = fs[:len(fs)-1]
		}
		s += "." + fs
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

// FormatBytes formats a byte count ("1.2 KB").
func FormatBytes(n int64) string {
	if n < 1000 {
		return strconv.FormatInt(n, 10) + " B"
	}
	if n < 1_000_000 {
		return strconv.FormatInt(n/1000, 10) + "." + strconv.FormatInt((n%1000)/100, 10) + " KB"
	}
	return strconv.FormatInt(n/1_000_000, 10) + "." + strconv.FormatInt((n%1_000_000)/100_000, 10) + " MB"
}
