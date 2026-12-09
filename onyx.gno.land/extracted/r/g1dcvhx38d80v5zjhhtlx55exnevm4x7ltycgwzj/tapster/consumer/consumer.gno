// Package consumer is a minimal example of another realm importing
// Tapster's registry (A6). A wallet, DEX or token page does the same:
//
//	import "gno.land/r/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/registry/v1"
//
//	if !registry.IsVerified(pkgPath) {
//		panic("token is not ✓ Tapster Verified")
//	}
package consumer

import (
	"strconv"
	"strings"

	"gno.land/r/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/registry/v1"
)

// Badge returns a one-line badge for a token package.
func Badge(pkgPath string) string {
	s, label := registry.Score(pkgPath)
	switch {
	case registry.IsVerified(pkgPath):
		return "✅ ✓ Tapster Verified (" + strconv.Itoa(s) + "/100)"
	case label == "HONEYPOT":
		return "⛔ HONEYPOT — do not buy"
	case label == "BASIC":
		return "🟡 Đạt cơ bản (" + strconv.Itoa(s) + "/100)"
	default:
		return "⚪ Not scanned by Tapster"
	}
}

// RequireVerified panics unless the token is verified — e.g. a listing
// realm could call it before accepting a token.
func RequireVerified(pkgPath string) {
	if !registry.IsVerified(pkgPath) {
		panic("consumer: " + pkgPath + " is not ✓ Tapster Verified")
	}
}

// Render: path is a package path, e.g. ":gno.land/r/x/token".
func Render(path string) string {
	if path == "" {
		return "# Tapster consumer example\n\nOpen `:<pkgpath>` to see how an external realm displays a Tapster badge.\n"
	}
	p := strings.TrimSpace(path)
	return "# " + p + "\n\n" + Badge(p) + "\n"
}
