// Package evidence holds the stateless building blocks Gibbor uses to make
// evidence tamper-evident on Gno.land. Any realm can import it:
//
//   - SHA-256 digest validation and normalisation (files never go on chain,
//     only their 64-char fingerprint does).
//   - Location commitments: a salted SHA-256 of a coordinate pair, so a
//     victim's position is sealed on chain at the moment of an SOS but is
//     only disclosed if and when its owner reveals it (e.g. to a court).
//   - Small display helpers shared by Render functions.
//
// Why salted? Latitude/longitude have very little entropy: an unsalted
// hash of "19.4326,-99.1332" can be brute-forced in seconds. The commitment
// therefore always binds a caller-chosen salt of at least MinSaltLen bytes.
package evidence

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	// HashHexLen is the length of a hex-encoded SHA-256 digest.
	HashHexLen = 64
	// MinSaltLen is the minimum salt length accepted by location commitments.
	MinSaltLen = 16
	// MaxSaltLen bounds the salt so a reveal cannot be used to spam storage.
	MaxSaltLen = 128
	// LocationDomain separates Gibbor location commitments from any other
	// SHA-256 preimage, and versions the preimage format.
	LocationDomain = "gibbor-loc:v1"
)

// Kinds of evidence a realm may accept.
const (
	KindAudio    = "audio"
	KindVideo    = "video"
	KindPhoto    = "photo"
	KindDocument = "document"
	KindOther    = "other"
)

var kinds = []string{KindAudio, KindVideo, KindPhoto, KindDocument, KindOther}

// Kinds returns the accepted evidence kinds, in display order.
func Kinds() []string {
	out := make([]string, len(kinds))
	copy(out, kinds)
	return out
}

// IsValidKind reports whether k is one of Kinds().
func IsValidKind(k string) bool {
	for _, v := range kinds {
		if v == k {
			return true
		}
	}
	return false
}

// KindIcon returns a small emoji for an evidence kind.
func KindIcon(k string) string {
	switch k {
	case KindAudio:
		return "🎙️"
	case KindVideo:
		return "🎥"
	case KindPhoto:
		return "📷"
	case KindDocument:
		return "📄"
	}
	return "📦"
}

// IsSHA256Hex reports whether s is exactly a lowercase hex SHA-256 digest.
func IsSHA256Hex(s string) bool {
	if len(s) != HashHexLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// NormalizeHash trims surrounding spaces, lowercases, strips an optional
// "0x" or "sha256:" prefix and validates the result. It returns the
// canonical digest and true, or "" and false when s is not a digest.
func NormalizeHash(s string) (string, bool) {
	s = strings.ToLower(strings.TrimSpace(s))
	s = strings.TrimPrefix(s, "sha256:")
	s = strings.TrimPrefix(s, "0x")
	if !IsSHA256Hex(s) {
		return "", false
	}
	return s, true
}

// HashString returns the hex SHA-256 of s.
func HashString(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// ValidCoordinates reports whether lat and lon are decimal degrees within
// range. They are kept as strings so the exact bytes the client hashed are
// the bytes that get verified (no float re-formatting).
func ValidCoordinates(lat, lon string) bool {
	if !isDecimal(lat) || !isDecimal(lon) {
		return false
	}
	la, err := strconv.ParseFloat(lat, 64)
	if err != nil || la < -90 || la > 90 {
		return false
	}
	lo, err := strconv.ParseFloat(lon, 64)
	if err != nil || lo < -180 || lo > 180 {
		return false
	}
	return true
}

// isDecimal accepts an optional sign, digits, and at most one dot with up
// to 7 fractional digits (~1 cm). It rejects exponents, spaces, "NaN", etc.
func isDecimal(s string) bool {
	if len(s) == 0 || len(s) > 16 {
		return false
	}
	i := 0
	if s[0] == '-' || s[0] == '+' {
		i = 1
	}
	digits, frac, dot := 0, 0, false
	for ; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '.':
			if dot {
				return false
			}
			dot = true
		case c >= '0' && c <= '9':
			if dot {
				frac++
			} else {
				digits++
			}
		default:
			return false
		}
	}
	return digits > 0 && frac <= 7 && (!dot || frac > 0)
}

// LocationPreimage returns the canonical bytes that a location commitment
// hashes: "gibbor-loc:v1|<lat>|<lon>|<salt>".
func LocationPreimage(lat, lon, salt string) string {
	return LocationDomain + "|" + lat + "|" + lon + "|" + salt
}

// CommitLocation returns the hex SHA-256 commitment of a coordinate pair.
// It panics on invalid coordinates or a salt outside [MinSaltLen, MaxSaltLen].
func CommitLocation(lat, lon, salt string) string {
	if !ValidCoordinates(lat, lon) {
		panic("evidence: invalid coordinates")
	}
	if !ValidSalt(salt) {
		panic("evidence: salt must be 16-128 printable characters without '|'")
	}
	return HashString(LocationPreimage(lat, lon, salt))
}

// ValidSalt reports whether salt has an acceptable length and contains only
// printable ASCII without the '|' separator.
func ValidSalt(salt string) bool {
	if len(salt) < MinSaltLen || len(salt) > MaxSaltLen {
		return false
	}
	for i := 0; i < len(salt); i++ {
		c := salt[i]
		if c < 0x21 || c > 0x7e || c == '|' {
			return false
		}
	}
	return true
}

// VerifyLocation reports whether (lat, lon, salt) opens commitment.
// It never panics: invalid input simply does not verify.
func VerifyLocation(commitment, lat, lon, salt string) bool {
	c, ok := NormalizeHash(commitment)
	if !ok || !ValidCoordinates(lat, lon) || !ValidSalt(salt) {
		return false
	}
	return HashString(LocationPreimage(lat, lon, salt)) == c
}

// ShortHash abbreviates a digest for display: "3f2a9c…b7e1".
func ShortHash(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:6] + "…" + h[len(h)-4:]
}

// ShortAddr abbreviates a bech32 address for display: "g1abcd…wxyz".
func ShortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

// Truncate cuts s to at most n runes, appending "…" when it was longer.
func Truncate(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n]) + "…"
}

// RuneLen returns the number of runes in s.
func RuneLen(s string) int {
	return len([]rune(s))
}
