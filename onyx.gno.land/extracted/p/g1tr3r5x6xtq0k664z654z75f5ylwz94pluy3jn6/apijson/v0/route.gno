package apijson

import (
	"errors"
	"net/url"
	"strconv"
	"strings"
)

const (
	// ManifestRoute is the conventional route name for realm discovery.
	ManifestRoute = "manifest"
	// DefaultLimit is the page size used when a route omits limit.
	DefaultLimit = 20
	// MaxLimit bounds the number of results encoded in one page.
	MaxLimit = 100
)

// Route holds the validated API route name and optional pagination arguments.
type Route struct {
	Name   string
	Cursor string
	Limit  int
}

// RoutePath builds the Render path for a named API route.
func RoutePath(name string) (string, error) {
	if !validPath(name) {
		return "", errors.New("invalid API route name")
	}
	return "api/" + name, nil
}

// ParseRoute recognizes the api namespace and validates the route and query.
// The second return value is false for Markdown paths, even if they contain a query.
// An invalid path in the api namespace returns true and an error.
func ParseRoute(path string) (Route, bool, error) {
	base, query, hasQuery := strings.Cut(path, "?")
	if base != "api" && !strings.HasPrefix(base, "api/") {
		return Route{}, false, nil
	}
	name := strings.TrimPrefix(base, "api/")
	if base == "api" || !validPath(name) {
		return Route{}, true, errors.New("invalid API route name")
	}
	route := Route{Name: name, Limit: DefaultLimit}
	if !hasQuery {
		return route, true, nil
	}
	if query == "" || len(query) > 2048 {
		return Route{}, true, errors.New("invalid API query")
	}
	options, err := url.ParseQuery(query)
	if err != nil || len(options) == 0 {
		return Route{}, true, errors.New("invalid API query")
	}
	for key, values := range options {
		if len(values) != 1 || values[0] == "" {
			return Route{}, true, errors.New("each API query option needs one nonempty value")
		}
		switch key {
		case "cursor":
			if _, err := decodeCursor(values[0]); err != nil {
				return Route{}, true, err
			}
			route.Cursor = values[0]
		case "limit":
			n, err := strconv.Atoi(values[0])
			if err != nil || !validLimit(n) || strconv.Itoa(n) != values[0] {
				return Route{}, true, errors.New("invalid API page limit")
			}
			route.Limit = n
		default:
			return Route{}, true, errors.New("unknown API query option")
		}
	}
	return route, true, nil
}

func validLimit(limit int) bool {
	return limit >= 1 && limit <= MaxLimit
}

// Path segments start with a lowercase letter. Hyphens and underscores may
// separate runs of letters or digits within a segment.
func validPath(path string) bool {
	if len(path) == 0 || len(path) > 256 {
		return false
	}
	for _, segment := range strings.Split(path, "/") {
		if len(segment) == 0 || segment[0] < 'a' || segment[0] > 'z' {
			return false
		}
		separator := false
		for i := 1; i < len(segment); i++ {
			c := segment[i]
			switch {
			case c >= 'a' && c <= 'z' || c >= '0' && c <= '9':
				separator = false
			case c == '-' || c == '_':
				if separator {
					return false
				}
				separator = true
			default:
				return false
			}
		}
		if separator {
			return false
		}
	}
	return true
}
