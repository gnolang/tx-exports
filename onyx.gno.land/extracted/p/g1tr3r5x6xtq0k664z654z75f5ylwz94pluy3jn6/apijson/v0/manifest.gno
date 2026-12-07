package apijson

import (
	"errors"
	"strings"
)

// RouteSpec is a route advertised by the realm in its API manifest.
type RouteSpec struct {
	Name        string
	Description string
	Paginated   bool
}

// Manifest describes a realm's API routes in a v1 envelope. Route order is preserved.
func Manifest(realmPath string, routes ...RouteSpec) (string, error) {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(realmPath, prefix) || !validPath(realmPath[len(prefix):]) {
		return "", errors.New("invalid manifest realm path")
	}
	entries := make([]Value, 0, len(routes))
	seen := make(map[string]bool, len(routes))
	for _, route := range routes {
		path, err := RoutePath(route.Name)
		if err != nil {
			return "", err
		}
		if seen[path] {
			return "", errors.New("duplicate manifest route: " + path)
		}
		seen[path] = true
		entry, err := Object(
			Field{Name: "name", Value: String(route.Name)},
			Field{Name: "path", Value: String(path)},
			Field{Name: "description", Value: String(route.Description)},
			Field{Name: "paginated", Value: Bool(route.Paginated)},
		)
		if err != nil {
			return "", err
		}
		entries = append(entries, entry)
	}
	data, err := Object(
		Field{Name: "realm", Value: String(realmPath)},
		Field{Name: "routes", Value: Array(entries...)},
	)
	if err != nil {
		return "", err
	}
	return Envelope(data, ""), nil
}
