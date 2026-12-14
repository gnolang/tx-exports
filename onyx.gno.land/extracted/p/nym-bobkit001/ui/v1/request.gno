package ui

import (
	"net/url"
	"sort"
	"strconv"
	"strings"
)

// Request is what a realm's Render receives, split into the route and the
// query: Render("tokens/BOB?page=2&sort=holders") has Route "tokens/BOB"
// and Query page=2, sort=holders. Forms rendered with action.Form submit
// back to the realm this way.
type Request struct {
	Base  string // the realm's URL, e.g. "/r/nym-bobkit001/gallery"
	Route string
	Query url.Values
}

// ParseRequest splits a Render path. base is the realm's URL path (use
// RealmURL with the realm's package path), used to build links back to it.
func ParseRequest(base, path string) Request {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	q, err := url.ParseQuery(query)
	if err != nil {
		q = url.Values{}
	}
	return Request{Base: strings.TrimRight(base, "/"), Route: strings.Trim(route, "/"), Query: q}
}

// RealmURL turns a package path into the URL gnoweb serves it at:
// "gno.land/r/nym-bobkit001/gallery" → "/r/nym-bobkit001/gallery".
func RealmURL(pkgPath string) string {
	if i := strings.IndexByte(pkgPath, '/'); i >= 0 && strings.Contains(pkgPath[:i], ".") {
		return pkgPath[i:]
	}
	if !strings.HasPrefix(pkgPath, "/") {
		return "/" + pkgPath
	}
	return pkgPath
}

// Get returns a query value, or "" if it is absent.
func (r Request) Get(key string) string {
	return r.Query.Get(key)
}

// Has reports whether the query has the key.
func (r Request) Has(key string) bool {
	_, ok := r.Query[key]
	return ok
}

// Int returns a query value as an integer within [min, max], or def when it
// is absent or not a number.
func (r Request) Int(key string, def, min, max int) int {
	v, err := strconv.Atoi(strings.TrimSpace(r.Query.Get(key)))
	if err != nil {
		v = def
	}
	if v < min {
		v = min
	}
	if v > max {
		v = max
	}
	return v
}

// Bool reports whether a query value is set to a true-ish value: "1",
// "true", "yes" or "on" (what a checked checkbox sends).
func (r Request) Bool(key string) bool {
	switch strings.ToLower(strings.TrimSpace(r.Query.Get(key))) {
	case "1", "true", "yes", "on":
		return true
	}
	return false
}

// Path returns the URL of a route in this realm, with an optional query
// given as key, value pairs: r.Path("tokens", "page", "2") →
// "/r/nym-bobkit001/gallery:tokens?page=2".
func (r Request) Path(route string, kv ...string) string {
	u := r.Base
	route = strings.Trim(route, "/")
	if route != "" {
		u += ":" + route
	}
	q := url.Values{}
	for i := 0; i+1 < len(kv); i += 2 {
		if kv[i+1] != "" {
			q.Set(kv[i], kv[i+1])
		}
	}
	if enc := encode(q); enc != "" {
		u += "?" + enc
	}
	return u
}

// With returns the URL of the current route with some query values
// replaced and the rest kept: on page 2 sorted by name, r.With("page", "3")
// keeps the sort. An empty value removes the key.
func (r Request) With(kv ...string) string {
	q := url.Values{}
	for k, vs := range r.Query {
		q[k] = append([]string(nil), vs...)
	}
	for i := 0; i+1 < len(kv); i += 2 {
		if kv[i+1] == "" {
			q.Del(kv[i])
		} else {
			q.Set(kv[i], kv[i+1])
		}
	}
	u := r.Base
	if r.Route != "" {
		u += ":" + r.Route
	}
	if enc := encode(q); enc != "" {
		u += "?" + enc
	}
	return u
}

// encode is url.Values.Encode with sorted keys, so links are stable.
func encode(q url.Values) string {
	keys := make([]string, 0, len(q))
	for k := range q {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	for _, k := range keys {
		for _, v := range q[k] {
			if b.Len() > 0 {
				b.WriteByte('&')
			}
			b.WriteString(url.QueryEscape(k) + "=" + url.QueryEscape(v))
		}
	}
	return b.String()
}
