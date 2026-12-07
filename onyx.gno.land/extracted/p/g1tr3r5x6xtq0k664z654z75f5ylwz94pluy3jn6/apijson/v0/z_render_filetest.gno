// PKGPATH: gno.land/r/example/main
package main

import (
	"gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0"
	"gno.land/p/nt/avl/v0"
)

var names avl.Tree

func Render(path string) string {
	route, matched, err := apijson.ParseRoute(path)
	if !matched {
		return "# Catalog"
	}
	if err != nil {
		return apijson.Envelope(apijson.String(err.Error()), "")
	}

	switch route.Name {
	case apijson.ManifestRoute:
		result, err := apijson.Manifest("gno.land/r/example/main",
			apijson.RouteSpec{Name: "items", Paginated: true},
		)
		if err != nil {
			return apijson.Envelope(apijson.String(err.Error()), "")
		}
		return result
	case "items":
		result, err := apijson.Page(&names, route.Cursor, route.Limit,
			func(_ string, value any) (apijson.Value, error) {
				return apijson.String(value.(string)), nil
			},
		)
		if err != nil {
			return apijson.Envelope(apijson.String(err.Error()), "")
		}
		return result
	}
	return apijson.Envelope(apijson.String("unknown API route"), "")
}

func main() {
	names.Set("ada", "Ada")
	names.Set("bob", "Bob")
	println(Render(""))
	println(Render("api/items?limit=1"))
	println(Render("api/items?cursor=v1.YWRh&limit=1"))
	println(Render("api/manifest"))
}

// Output:
// # Catalog
// {"v":1,"data":["Ada"],"next":"v1.YWRh"}
// {"v":1,"data":["Bob"],"next":null}
// {"v":1,"data":{"realm":"gno.land/r/example/main","routes":[{"name":"items","path":"api/items","description":"","paginated":true}]},"next":null}
