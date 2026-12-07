package attestbig

// Same import set as the real realm, trivial body: this exists to tell whether
// an import is what the approver oracle refuses, or something else is.
// padding line 00: this comment exists only to make the package larger
// padding line 01: this comment exists only to make the package larger
// padding line 02: this comment exists only to make the package larger
// padding line 03: this comment exists only to make the package larger
// padding line 04: this comment exists only to make the package larger
// padding line 05: this comment exists only to make the package larger
// padding line 06: this comment exists only to make the package larger
// padding line 07: this comment exists only to make the package larger
// padding line 08: this comment exists only to make the package larger
// padding line 09: this comment exists only to make the package larger
// padding line 10: this comment exists only to make the package larger
// padding line 11: this comment exists only to make the package larger
// padding line 12: this comment exists only to make the package larger
// padding line 13: this comment exists only to make the package larger
// padding line 14: this comment exists only to make the package larger
// padding line 15: this comment exists only to make the package larger
// padding line 16: this comment exists only to make the package larger
// padding line 17: this comment exists only to make the package larger
// padding line 18: this comment exists only to make the package larger
// padding line 19: this comment exists only to make the package larger
// padding line 20: this comment exists only to make the package larger
// padding line 21: this comment exists only to make the package larger
// padding line 22: this comment exists only to make the package larger
// padding line 23: this comment exists only to make the package larger
// padding line 24: this comment exists only to make the package larger
// padding line 25: this comment exists only to make the package larger
// padding line 26: this comment exists only to make the package larger
// padding line 27: this comment exists only to make the package larger
// padding line 28: this comment exists only to make the package larger
// padding line 29: this comment exists only to make the package larger
// padding line 30: this comment exists only to make the package larger
// padding line 31: this comment exists only to make the package larger
// padding line 32: this comment exists only to make the package larger
// padding line 33: this comment exists only to make the package larger
// padding line 34: this comment exists only to make the package larger
// padding line 35: this comment exists only to make the package larger
// padding line 36: this comment exists only to make the package larger
// padding line 37: this comment exists only to make the package larger
// padding line 38: this comment exists only to make the package larger
// padding line 39: this comment exists only to make the package larger
// padding line 40: this comment exists only to make the package larger
// padding line 41: this comment exists only to make the package larger
// padding line 42: this comment exists only to make the package larger
// padding line 43: this comment exists only to make the package larger
// padding line 44: this comment exists only to make the package larger
// padding line 45: this comment exists only to make the package larger
// padding line 46: this comment exists only to make the package larger
// padding line 47: this comment exists only to make the package larger
// padding line 48: this comment exists only to make the package larger
// padding line 49: this comment exists only to make the package larger
// padding line 50: this comment exists only to make the package larger
// padding line 51: this comment exists only to make the package larger
// padding line 52: this comment exists only to make the package larger
// padding line 53: this comment exists only to make the package larger
// padding line 54: this comment exists only to make the package larger
// padding line 55: this comment exists only to make the package larger
// padding line 56: this comment exists only to make the package larger
// padding line 57: this comment exists only to make the package larger
// padding line 58: this comment exists only to make the package larger
// padding line 59: this comment exists only to make the package larger
// padding line 60: this comment exists only to make the package larger
// padding line 61: this comment exists only to make the package larger
// padding line 62: this comment exists only to make the package larger
// padding line 63: this comment exists only to make the package larger
// padding line 64: this comment exists only to make the package larger
// padding line 65: this comment exists only to make the package larger
// padding line 66: this comment exists only to make the package larger
// padding line 67: this comment exists only to make the package larger
// padding line 68: this comment exists only to make the package larger
// padding line 69: this comment exists only to make the package larger
// padding line 70: this comment exists only to make the package larger
// padding line 71: this comment exists only to make the package larger
// padding line 72: this comment exists only to make the package larger
// padding line 73: this comment exists only to make the package larger
// padding line 74: this comment exists only to make the package larger
// padding line 75: this comment exists only to make the package larger
// padding line 76: this comment exists only to make the package larger
// padding line 77: this comment exists only to make the package larger
// padding line 78: this comment exists only to make the package larger
// padding line 79: this comment exists only to make the package larger
// padding line 80: this comment exists only to make the package larger
// padding line 81: this comment exists only to make the package larger
// padding line 82: this comment exists only to make the package larger
// padding line 83: this comment exists only to make the package larger
// padding line 84: this comment exists only to make the package larger
// padding line 85: this comment exists only to make the package larger
// padding line 86: this comment exists only to make the package larger
// padding line 87: this comment exists only to make the package larger
// padding line 88: this comment exists only to make the package larger
// padding line 89: this comment exists only to make the package larger
// padding line 90: this comment exists only to make the package larger
// padding line 91: this comment exists only to make the package larger
// padding line 92: this comment exists only to make the package larger
// padding line 93: this comment exists only to make the package larger
// padding line 94: this comment exists only to make the package larger
// padding line 95: this comment exists only to make the package larger
// padding line 96: this comment exists only to make the package larger
// padding line 97: this comment exists only to make the package larger
// padding line 98: this comment exists only to make the package larger
// padding line 99: this comment exists only to make the package larger
// padding line 100: this comment exists only to make the package larger
// padding line 101: this comment exists only to make the package larger
// padding line 102: this comment exists only to make the package larger
// padding line 103: this comment exists only to make the package larger
// padding line 104: this comment exists only to make the package larger
// padding line 105: this comment exists only to make the package larger
// padding line 106: this comment exists only to make the package larger
// padding line 107: this comment exists only to make the package larger
// padding line 108: this comment exists only to make the package larger
// padding line 109: this comment exists only to make the package larger
// padding line 110: this comment exists only to make the package larger
// padding line 111: this comment exists only to make the package larger
// padding line 112: this comment exists only to make the package larger
// padding line 113: this comment exists only to make the package larger
// padding line 114: this comment exists only to make the package larger
// padding line 115: this comment exists only to make the package larger
// padding line 116: this comment exists only to make the package larger
// padding line 117: this comment exists only to make the package larger
// padding line 118: this comment exists only to make the package larger
// padding line 119: this comment exists only to make the package larger

import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"strings"
)

func Sum(s string) string {
	b := sha256.Sum256([]byte(strings.TrimSpace(s)))
	return strconv.Itoa(len(b))
}

func Height() int64 { return runtime.ChainHeight() }
