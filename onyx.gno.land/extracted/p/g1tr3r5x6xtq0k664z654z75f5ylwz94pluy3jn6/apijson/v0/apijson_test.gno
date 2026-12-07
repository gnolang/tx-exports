package apijson

import (
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/avl/rotree/v0"
	"gno.land/p/nt/avl/v0"
)

func TestJSONEscaping(t *testing.T) {
	value := "\"\\\n\r\t\b\f\x00\x01\x0b\x1f café 🌿\u2028\u2029"
	want := "\"\\\"\\\\\\u000a\\u000d\\u0009\\u0008\\u000c\\u0000\\u0001\\u000b\\u001f café 🌿\\u2028\\u2029\""
	if got := Quote(value); got != want {
		t.Fatalf("Quote() = %q, want %q", got, want)
	}
	if got := Quote("\xff"); got != "\"�\"" {
		t.Fatalf("Quote() invalid UTF-8 = %q", got)
	}
}

func TestEnvelope(t *testing.T) {
	data, err := Object(
		Field{Name: "a\"b", Value: String("x\n")},
		Field{Name: "number", Value: Int64(9007199254740993)},
		Field{Name: "array", Value: Array(Bool(false), Value{})},
	)
	if err != nil {
		t.Fatal(err)
	}
	want := "{\"v\":1,\"data\":{\"a\\\"b\":\"x\\u000a\",\"number\":9007199254740993,\"array\":[false,null]},\"next\":\"a\\\"\\u000a\"}"
	if got := Envelope(data, "a\"\n"); got != want {
		t.Fatalf("Envelope() = %s, want %s", got, want)
	}
	if got := Envelope(Value{}, ""); got != "{\"v\":1,\"data\":null,\"next\":null}" {
		t.Fatalf("Envelope() with null data = %s", got)
	}
	if _, err := Object(Field{Name: "a"}, Field{Name: "a"}); err == nil {
		t.Fatal("expected duplicate field rejection")
	}
}

func TestRouteAndMarkdownDispatch(t *testing.T) {
	for _, path := range []string{"", "home", "docs/api", "apiary/details", "guide?limit=bad"} {
		if _, matched, err := ParseRoute(path); matched || err != nil {
			t.Fatalf("ParseRoute(%q) must leave the Markdown path to the realm", path)
		}
	}
	path, err := RoutePath("tokens/my-list")
	if err != nil || path != "api/tokens/my-list" {
		t.Fatalf("RoutePath() = %q, %v", path, err)
	}
	got, matched, err := ParseRoute(path)
	if err != nil || !matched || got != (Route{Name: "tokens/my-list", Limit: DefaultLimit}) {
		t.Fatalf("ParseRoute(%q) = %v, %v, %v", path, got, matched, err)
	}
	got, matched, err = ParseRoute(path + "?limit=100&cursor=v1.YQ")
	if err != nil || !matched || got != (Route{Name: "tokens/my-list", Limit: MaxLimit, Cursor: "v1.YQ"}) {
		t.Fatalf("ParseRoute() with pagination = %v, %v, %v", got, matched, err)
	}
}

func TestInvalidRoutes(t *testing.T) {
	for _, name := range []string{"", "../items", "items/", "items//all", "a/..", "Foo", "a--b", "a-", "line\nbreak"} {
		if _, err := RoutePath(name); err == nil {
			t.Fatalf("RoutePath(%q) must reject invalid names", name)
		}
		if _, matched, err := ParseRoute("api/" + name); !matched || err == nil {
			t.Fatalf("invalid API route %q should be recognized and rejected", name)
		}
	}
	for _, path := range []string{
		"api", "api/items?", "api/items?limit=0", "api/items?limit=101", "api/items?limit=01",
		"api/items?limit=1&limit=2", "api/items?other=x", "api/items?cursor=",
		"api/items?cursor=%ZZ", "api/items?cursor=v1.YQ%0A", "api/items%2fother",
	} {
		if _, matched, err := ParseRoute(path); !matched || err == nil {
			t.Fatalf("ParseRoute(%q) must recognize and reject invalid API paths", path)
		}
	}
}

func TestPageAndFinalCursor(t *testing.T) {
	tree := avl.NewTree()
	for _, key := range []string{"b", "c", "a\x00", "a"} {
		tree.Set(key, key)
	}
	source := rotree.Wrap(tree, nil)
	calls := 0
	encode := func(key string, value any) (Value, error) {
		calls++
		return String(value.(string)), nil
	}
	assertPage(t, source, "", 2, encode, "{\"v\":1,\"data\":[\"a\",\"a\\u0000\"],\"next\":\"v1.YQA\"}")
	if calls != 2 {
		t.Fatalf("page encoder called %d times, want 2", calls)
	}
	assertPage(t, source, "v1.YQA", 2, encode, "{\"v\":1,\"data\":[\"b\",\"c\"],\"next\":null}")
	assertPage(t, source, "v1.YQ", 1, encode, "{\"v\":1,\"data\":[\"a\\u0000\"],\"next\":\"v1.YQA\"}")
	tree.Remove("a")
	assertPage(t, source, "v1.YQ", 1, encode, "{\"v\":1,\"data\":[\"a\\u0000\"],\"next\":\"v1.YQA\"}")
	assertPage(t, source, "v1.eg", 2, encode, "{\"v\":1,\"data\":[],\"next\":null}")
}

func TestEmptyPageAndEmptyKey(t *testing.T) {
	tree := avl.NewTree()
	encode := func(key string, value any) (Value, error) { return String(key), nil }
	assertPage(t, tree, "", 2, encode, "{\"v\":1,\"data\":[],\"next\":null}")
	tree.Set("", 0)
	tree.Set("a", 1)
	assertPage(t, tree, "", 1, encode, "{\"v\":1,\"data\":[\"\"],\"next\":\"v1.\"}")
	assertPage(t, tree, "v1.", 2, encode, "{\"v\":1,\"data\":[\"a\"],\"next\":null}")
}

func TestInvalidPageInput(t *testing.T) {
	tree := avl.NewTree()
	encode := func(key string, value any) (Value, error) { return String(key), nil }
	for _, cursor := range []string{"bad", "v2.YQ", "v1.YQ==", "v1.YR", "v1.YQ\n", "v1." + strings.Repeat("Y", 1400)} {
		if got, err := Page(tree, cursor, 1, encode); err == nil || got != "" {
			t.Fatalf("Page() accepted invalid cursor %q", cursor)
		}
	}
	for _, limit := range []int{-1, 0, MaxLimit + 1} {
		if _, err := Page(tree, "", limit, encode); err == nil {
			t.Fatalf("Page() accepted invalid limit %d", limit)
		}
	}
	tree.Set("a", 1)
	if got, err := Page(tree, "", 1, func(string, any) (Value, error) { return Value{}, errors.New("encoder failed") }); err == nil || err.Error() != "encoder failed" || got != "" {
		t.Fatalf("Page() must propagate an encoder failure, got %q, %v", got, err)
	}
}

func TestManifest(t *testing.T) {
	const realmPath = "gno.land/r/example/catalog"
	got, err := Manifest(realmPath,
		RouteSpec{Name: "manifest"},
		RouteSpec{Name: "items", Description: "Quotes \"and\" newlines\n", Paginated: true},
	)
	want := "{\"v\":1,\"data\":{\"realm\":\"gno.land/r/example/catalog\",\"routes\":[{\"name\":\"manifest\",\"path\":\"api/manifest\",\"description\":\"\",\"paginated\":false},{\"name\":\"items\",\"path\":\"api/items\",\"description\":\"Quotes \\\"and\\\" newlines\\u000a\",\"paginated\":true}]},\"next\":null}"
	if err != nil || got != want {
		t.Fatalf("Manifest() = %s, %v, want %s", got, err, want)
	}
	if got, err := Manifest(realmPath); err != nil || got != "{\"v\":1,\"data\":{\"realm\":\"gno.land/r/example/catalog\",\"routes\":[]},\"next\":null}" {
		t.Fatalf("Manifest() with zero routes = %s, %v", got, err)
	}
	for _, path := range []string{"", "gno.land/p/example/catalog", "gno.land/r/example/../catalog"} {
		if _, err := Manifest(path); err == nil {
			t.Fatalf("Manifest(%q) accepted invalid realm", path)
		}
	}
	if _, err := Manifest(realmPath, RouteSpec{Name: "items"}, RouteSpec{Name: "items"}); err == nil {
		t.Fatal("expected duplicate manifest route rejection")
	}
}

func assertPage(t *testing.T, tree OrderedTree, cursor string, limit int, encode func(string, any) (Value, error), want string) {
	got, err := Page(tree, cursor, limit, encode)
	if err != nil || got != want {
		t.Fatalf("Page(cursor=%q, limit=%d) = %s, %v, want %s", cursor, limit, got, err, want)
	}
}
