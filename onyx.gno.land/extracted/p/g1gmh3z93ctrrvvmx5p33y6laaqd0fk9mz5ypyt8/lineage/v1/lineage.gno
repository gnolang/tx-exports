// Package lineage provides the shared validation and attribution-display
// primitives for Palimpsest. It is a pure package: it holds no state and can
// be imported by any other realm.
package lineage

import "strings"

const (
	Paper   = "#F7F3EA"
	Ink     = "#1A1611"
	Muted   = "#6B6257"
	Rule    = "#D8CFBC"
	Oxblood = "#7A2E2E"
	Gold    = "#B98A2F"
)

// NamespaceOf returns the address namespace of a Gno package path, or "" when
// the path is not an address-namespaced realm/package. Named namespaces are
// intentionally rejected: a realm cannot verify who registered a name.
func NamespaceOf(path string) string {
	if len(path) == 0 || len(path) > 256 {
		return ""
	}
	parts := strings.Split(path, "/")
	if len(parts) < 4 || parts[0] != "gno.land" {
		return ""
	}
	if parts[1] != "r" && parts[1] != "p" {
		return ""
	}
	ns := parts[2]
	if len(ns) < 40 || !strings.HasPrefix(ns, "g1") {
		return ""
	}
	return ns
}

// ValidRealmPath reports whether path is an address-namespaced realm path with
// a package name. Path-shaped values are data, never authority (see security guide).
func ValidRealmPath(path string) bool {
	if len(path) == 0 || len(path) > 256 || strings.ContainsAny(path, " \n\t\\") {
		return false
	}
	if !strings.HasPrefix(path, "gno.land/r/") {
		return false
	}
	if NamespaceOf(path) == "" {
		return false
	}
	parts := strings.Split(path, "/")
	if len(parts) < 4 || parts[len(parts)-1] == "" {
		return false
	}
	for i := 1; i < len(parts); i++ {
		if parts[i] == "." || parts[i] == ".." {
			return false
		}
	}
	return true
}

// ValidHash reports whether s is a 64-character lowercase hex SHA-256 digest.
func ValidHash(s string) bool {
	if len(s) != 64 {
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

func xmlEscape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	s = strings.ReplaceAll(s, "'", "&apos;")
	return s
}

// Short returns a shortened address or hash for display.
func Short(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:10] + "…" + s[len(s)-4:]
}

// AttributionBadgeSVG returns a self-contained SVG badge string. It depends on
// no other package so any realm can embed it in gnoweb Render output.
func AttributionBadgeSVG(title, parentPath, author, forkID string) string {
	t := xmlEscape(title)
	p := xmlEscape(Short(parentPath))
	a := xmlEscape(Short(author))
	f := xmlEscape(forkID)
	return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"520\" height=\"120\" viewBox=\"0 0 520 120\">" +
		"<rect width=\"520\" height=\"120\" fill=\"" + Paper + "\"/>" +
		"<rect x=\"0\" y=\"0\" width=\"8\" height=\"120\" fill=\"" + Oxblood + "\"/>" +
		"<rect x=\"8\" y=\"0\" width=\"512\" height=\"1\" fill=\"" + Rule + "\"/>" +
		"<text x=\"24\" y=\"34\" fill=\"" + Ink + "\" font-family=\"Georgia,serif\" font-size=\"21\">" + t + "</text>" +
		"<text x=\"24\" y=\"62\" fill=\"" + Muted + "\" font-family=\"monospace\" font-size=\"12\">FORK № " + f + " · FROM " + p + "</text>" +
		"<text x=\"24\" y=\"88\" fill=\"" + Ink + "\" font-family=\"monospace\" font-size=\"12\">AUTHOR " + a + "</text>" +
		"<circle cx=\"496\" cy=\"92\" r=\"5\" fill=\"" + Gold + "\"/>" +
		"</svg>"
}
