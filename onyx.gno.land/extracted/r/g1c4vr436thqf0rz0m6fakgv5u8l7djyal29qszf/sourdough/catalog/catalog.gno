// Package catalog lists the Sourdough templates with the source hash of each
// published version. Versions can be added but never changed.
package catalog

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf/sourdough/crumb"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const pageSize = 20

type release struct {
	slug    string
	version string
	path    string
	hash    string
	summary string
	height  int64
}

var (
	admin    address
	releases avl.Tree // padded sequence -> *release
	known    avl.Tree // slug@version -> true
	latest   avl.Tree // slug -> *release
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

// Register publishes a template version. Only the admin can call it, and an
// existing version cannot be replaced.
func Register(cur realm, slug, version, path, hash, summary string) {
	if cur.Previous().Address() != admin {
		panic("only the admin can register templates")
	}
	if !only(slug, 32, "abcdefghijklmnopqrstuvwxyz0123456789-") {
		panic("invalid slug")
	}
	if !only(version, 16, "0123456789.") {
		panic("invalid version")
	}
	if !strings.HasPrefix(path, "gno.land/r/") || !only(path, 128, "abcdefghijklmnopqrstuvwxyz0123456789_/.") {
		panic("invalid path")
	}
	if len(hash) != 64 || !only(hash, 64, "0123456789abcdef") {
		panic("hash must be 64 lowercase hex characters")
	}
	summary, err := crumb.Clean(summary, 140)
	if err != nil {
		panic(err.Error())
	}
	id := slug + "@" + version
	if known.Has(id) {
		panic(id + " is already registered")
	}

	r := &release{slug, version, path, hash, summary, runtime.ChainHeight()}
	known.Set(id, true)
	releases.Set(key(releases.Size()), r)
	latest.Set(slug, r)
	chain.Emit("Registered", "slug", slug, "version", version, "path", path, "hash", hash)
}

// Admin returns the only address that can register templates.
func Admin() address {
	return admin
}

// Render lists the latest version of every template.
//
//	""              templates
//	"page/2"        another page
//	"history/2"     every version, oldest first
//	"json/2"        templates as JSON, for the CLI and the web app
func Render(path string) string {
	if path == "json" || strings.HasPrefix(path, "json/") {
		return renderJSON(path)
	}
	tree, prefix, title := &latest, "page/", "# Sourdough catalog\n\n"
	if strings.HasPrefix(path, "history/") {
		tree, prefix, title = &releases, "history/", "# Every published version\n\n"
	}
	pages := crumb.Pages(tree.Size(), pageSize)
	page := crumb.PageOf(path, prefix, pages)

	var b strings.Builder
	b.WriteString(title)
	b.WriteString("Live apps you can copy into your own project. Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + ".\n\n")
	each(tree, page, func(r *release) {
		b.WriteString("## " + sanitize.InlineText(r.slug+" "+r.version) + "\n\n")
		b.WriteString(sanitize.InlineText(r.summary) + "\n\n")
		b.WriteString("- [Open the app](" + strings.TrimPrefix(r.path, "gno.land") + ")\n")
		b.WriteString("- Source hash: `" + r.hash + "`\n")
		b.WriteString("- Copy: `npx github:SannyDermawan/Sourdough- new " + r.slug + " my-" + r.slug + "`\n\n")
	})
	return b.String()
}

func renderJSON(path string) string {
	pages := crumb.Pages(latest.Size(), pageSize)
	page := crumb.PageOf(path, "json/", pages)
	var items []string
	each(&latest, page, func(r *release) {
		items = append(items, `{"slug":`+crumb.JSON(r.slug)+
			`,"version":`+crumb.JSON(r.version)+
			`,"path":`+crumb.JSON(r.path)+
			`,"hash":`+crumb.JSON(r.hash)+
			`,"summary":`+crumb.JSON(r.summary)+
			`,"height":`+strconv.FormatInt(r.height, 10)+`}`)
	})
	return `{"total":` + strconv.Itoa(latest.Size()) +
		`,"page":` + strconv.Itoa(page) +
		`,"pages":` + strconv.Itoa(pages) +
		`,"templates":[` + strings.Join(items, ",") + `]}`
}

func each(tree *avl.Tree, page int, visit func(*release)) {
	tree.IterateByOffset((page-1)*pageSize, pageSize, func(_ string, value any) bool {
		visit(value.(*release))
		return false
	})
}

// only reports whether s has 1 to max bytes, all of them in allowed.
func only(s string, max int, allowed string) bool {
	if s == "" || len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		if strings.IndexByte(allowed, s[i]) < 0 {
			return false
		}
	}
	return true
}

func key(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}
