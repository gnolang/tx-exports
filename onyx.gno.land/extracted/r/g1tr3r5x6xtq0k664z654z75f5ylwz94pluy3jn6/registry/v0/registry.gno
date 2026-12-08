// Package registry stores namespace-authorized Typeglass manifests.
package registry

import (
	"strings"

	"gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0"
)

const (
	realmPrefix  = "gno.land/r/"
	maxRealmPath = 240
)

// Records are validated, immutable JSON responses with the publisher included.
var records = make(map[string]string)

// Publish creates a manifest for an address-based realm path.
func Publish(cur realm, realmPath, description, units, riskFlags, suggestedWidgets, descriptions, functionRiskFlags string) {
	publisher := authorize(cur, realmPath)
	if _, exists := records[realmPath]; exists {
		panic("manifest already published")
	}
	records[realmPath] = manifestJSON(realmPath, publisher, description, units, riskFlags, suggestedWidgets, descriptions, functionRiskFlags)
}

// Update replaces an existing manifest in the caller's address namespace.
func Update(cur realm, realmPath, description, units, riskFlags, suggestedWidgets, descriptions, functionRiskFlags string) {
	publisher := authorize(cur, realmPath)
	if _, exists := records[realmPath]; !exists {
		panic("manifest is missing")
	}
	records[realmPath] = manifestJSON(realmPath, publisher, description, units, riskFlags, suggestedWidgets, descriptions, functionRiskFlags)
}

// Lookup returns the stored envelope, or an envelope with null data for a missing entry.
func Lookup(realmPath string) string {
	namespace(realmPath)
	if data, exists := records[realmPath]; exists {
		return data
	}
	return apijson.Envelope(apijson.Value{}, "")
}

// Render serves Markdown and the api/manifest/<namespace>/<realm> lookup route.
func Render(path string) string {
	route, matched, err := apijson.ParseRoute(path)
	if !matched {
		return "# Typeglass Manifest Registry\n\nLookup path: api/manifest/<address>/<realm>"
	}
	const prefix = "manifest/"
	if err != nil || strings.Contains(path, "?") || !strings.HasPrefix(route.Name, prefix) {
		panic("invalid registry API route")
	}
	return Lookup(realmPrefix + route.Name[len(prefix):])
}

func authorize(cur realm, realmPath string) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() || namespace(realmPath) != caller.String() {
		panic("caller does not own address namespace")
	}
	return caller
}

func namespace(path string) string {
	if len(path) > maxRealmPath || !strings.HasPrefix(path, realmPrefix) ||
		strings.HasSuffix(path, "_test") || strings.HasSuffix(path, "_filetest") {
		panic("invalid address-based realm path")
	}
	parts := strings.Split(path[len(realmPrefix):], "/")
	if len(parts) < 2 || !strings.HasPrefix(parts[0], "g1") || !address(parts[0]).IsValid() {
		panic("invalid address-based realm path")
	}
	for _, part := range parts {
		if !validPathSegment(part) {
			panic("invalid address-based realm path")
		}
	}
	return parts[0]
}

// Match the pinned Gno path-segment grammar without rewriting the input.
func validPathSegment(part string) bool {
	if len(part) == 0 || part[0] < 'a' || part[0] > 'z' {
		return false
	}
	separator := false
	for i := 1; i < len(part); i++ {
		c := part[i]
		switch {
		case c >= 'a' && c <= 'z' || c >= '0' && c <= '9':
			separator = false
		case (c == '-' || c == '_') && !separator:
			separator = true
		default:
			return false
		}
	}
	return !separator
}
