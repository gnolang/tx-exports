package catalog

import (
	"encoding/base64"
	"strconv"
	"strings"
	"testing"
)

const (
	other     address = "g15ygc93p8uhne9nm2cj2l276rzfl0e00ryy65dv"
	emptyPage         = "{\"v\":1,\"data\":[],\"next\":null}"
)

func TestOwnerManagesEntries(cur realm, t *testing.T) {
	const path = "gno.land/r/gnoland/wugnot"
	if count := Count(); count != 0 {
		t.Fatalf("initial Count() = %d", count)
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	AddEntry(cross(cur), path, "Wrapped GNOT")
	assertRender(t, "api/entries", "{\"v\":1,\"data\":[{\"realm\":\""+path+"\",\"description\":\"Wrapped GNOT\"}],\"next\":null}")

	assertRejected(t, "catalog entry already exists", func() {
		AddEntry(cross(cur), path, "Duplicate")
	})
	UpdateEntry(cross(cur), path, "Updated description")
	if Count() != 1 {
		t.Fatal("updating an entry changed the count")
	}
	assertRender(t, "", "# Typeglass Realm Catalog\n\n- ["+path+"](/r/gnoland/wugnot) — Updated description")
	RemoveEntry(cross(cur), path)
	if Count() != 0 {
		t.Fatal("removing the last entry did not empty the catalog")
	}
	assertRender(t, "api/entries", emptyPage)
	assertRejected(t, "catalog entry is missing", func() {
		UpdateEntry(cross(cur), path, "Missing")
	})
	assertRejected(t, "catalog entry is missing", func() {
		RemoveEntry(cross(cur), path)
	})
}

func TestRejectOtherAccountAndIntermediary(cur realm, t *testing.T) {
	const path = "gno.land/r/demo/catalog"
	testing.SetRealm(testing.NewUserRealm(owner))
	AddEntry(cross(cur), path, "Original")

	testing.SetRealm(testing.NewUserRealm(other))
	if Count() != 1 {
		t.Fatal("second account could not read the count")
	}
	assertRender(t, "api/entries", "{\"v\":1,\"data\":[{\"realm\":\""+path+"\",\"description\":\"Original\"}],\"next\":null}")
	assertRejected(t, "catalog owner required", func() {
		AddEntry(cross(cur), "gno.land/r/demo/other", "Unauthorized")
	})
	assertRejected(t, "catalog owner required", func() {
		UpdateEntry(cross(cur), path, "Unauthorized")
	})
	assertRejected(t, "catalog owner required", func() {
		RemoveEntry(cross(cur), path)
	})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/intermediary"))
	assertRejected(t, "direct user call required", func() {
		AddEntry(cross(cur), "gno.land/r/demo/other", "Via a realm")
	})

	testing.SetRealm(testing.NewUserRealm(owner))
	RemoveEntry(cross(cur), path)
}

func TestValidateAndBoundEntries(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	for _, path := range []string{
		"", "https://gno.land/r/demo", "gno.land/p/demo", "gno.land/r/",
		"gno.land/r/Demo", "gno.land/r/demo//v0", "gno.land/r/demo/../v0",
		"gno.land/r/demo/a-_b", "gno.land/r/demo/a-", "gno.land/r/demo/a?tab=1",
		"gno.land/r/demo/a%2fb", "gno.land/r/demo_test", "gno.land/r/demo_filetest",
		realmPrefix + strings.Repeat("a", maxPathBytes-len(realmPrefix)+1),
	} {
		assertRejected(t, "invalid realm path", func() {
			AddEntry(cross(cur), path, "Description")
		})
	}
	path := realmPrefix + strings.Repeat("a", maxPathBytes-len(realmPrefix))
	AddEntry(cross(cur), path, strings.Repeat("é", maxDescription/2))
	for _, description := range []string{
		"", "   ", "one\ntwo", "one\u2028two", "\xff", strings.Repeat("é", maxDescription/2+1),
	} {
		assertRejected(t, "invalid entry description", func() {
			AddEntry(cross(cur), "gno.land/r/demo", description)
		})
		assertRejected(t, "invalid entry description", func() {
			UpdateEntry(cross(cur), path, description)
		})
	}
	for i := 1; i < maxEntries; i++ {
		AddEntry(cross(cur), "gno.land/r/demo/r"+strconv.Itoa(i), "Description")
	}
	assertRejected(t, "catalog is full", func() {
		AddEntry(cross(cur), "gno.land/r/demo/overflow", "Description")
	})
	UpdateEntry(cross(cur), path, "Updated at capacity")
	RemoveEntry(cross(cur), path)
	AddEntry(cross(cur), "gno.land/r/demo/replacement", "Description")
	if Count() != maxEntries {
		t.Fatalf("Count() = %d, want %d", Count(), maxEntries)
	}
	for i := 1; i < maxEntries; i++ {
		RemoveEntry(cross(cur), "gno.land/r/demo/r"+strconv.Itoa(i))
	}
	RemoveEntry(cross(cur), "gno.land/r/demo/replacement")
}

func TestRenderPaginationAndEscaping(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	assertRender(t, "", "# Typeglass Realm Catalog\n\nNo realms have been added.")
	assertRender(t, "api/entries", emptyPage)

	const a = "gno.land/r/demo/a"
	const b = "gno.land/r/demo/b"
	const c = "gno.land/r/demo/c"
	AddEntry(cross(cur), c, "Third")
	AddEntry(cross(cur), a, "First")
	AddEntry(cross(cur), b, "Second \"quoted\" \\ <tag>")
	cursor := func(path string) string {
		return "v1." + base64.RawURLEncoding.EncodeToString([]byte(path))
	}
	const first = "{\"realm\":\"" + a + "\",\"description\":\"First\"}"
	const second = "{\"realm\":\"" + b + "\",\"description\":\"Second \\\"quoted\\\" \\\\ <tag>\"}"
	const third = "{\"realm\":\"" + c + "\",\"description\":\"Third\"}"
	assertRender(t, "api/entries?limit=1", "{\"v\":1,\"data\":["+first+"],\"next\":\""+cursor(a)+"\"}")
	assertRender(t, "api/entries?limit=1&cursor="+cursor(a), "{\"v\":1,\"data\":["+second+"],\"next\":\""+cursor(b)+"\"}")
	assertRender(t, "api/entries?limit=1&cursor="+cursor(b), "{\"v\":1,\"data\":["+third+"],\"next\":null}")
	assertRender(t, "api/entries?cursor="+cursor(c), emptyPage)
	assertRender(t, "api/entries", "{\"v\":1,\"data\":["+first+","+second+","+third+"],\"next\":null}")
	assertRender(t, "api/entries?cursor=bad", "{\"v\":1,\"data\":\"invalid API cursor\",\"next\":null}")
	assertRender(t, "api/entries?limit=101", "{\"v\":1,\"data\":\"invalid API page limit\",\"next\":null}")
	assertRender(t, "api/other", "{\"v\":1,\"data\":\"unknown API route\",\"next\":null}")
	if got := Render(""); !strings.Contains(got, "Second \"quoted\" \\\\ \\<tag\\>") {
		t.Fatalf("Markdown did not escape the description: %s", got)
	}

	RemoveEntry(cross(cur), a)
	assertRender(t, "api/entries?cursor="+cursor(a), "{\"v\":1,\"data\":["+second+","+third+"],\"next\":null}")
	RemoveEntry(cross(cur), b)
	RemoveEntry(cross(cur), c)
}

func assertRender(t *testing.T, path, want string) {
	t.Helper()
	if got := Render(path); got != want {
		t.Fatalf("Render(%q) = %s, want %s", path, got, want)
	}
}

func assertRejected(t *testing.T, want string, call func()) {
	t.Helper()
	before := Render("api/entries?limit=100")
	var didPanic any
	didAbort := revive(func() {
		defer func() { didPanic = recover() }()
		call()
	})
	if didAbort != want && didPanic != want {
		t.Fatalf("expected rejection %q, got abort %v and panic %v", want, didAbort, didPanic)
	}
	assertRender(t, "api/entries?limit=100", before)
}
