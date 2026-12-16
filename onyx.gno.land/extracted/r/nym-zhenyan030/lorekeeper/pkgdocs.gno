package lorekeeper

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/sys/users"
)

// Package docs: every realm and package on the chain can have a page of
// community documentation, kept next to its code.
//
// The page for gno.land/r/alice/app is the slug "r.alice.app": the path
// without its domain, with dots for slashes. Package path elements never
// contain a dot, so the mapping goes both ways, and these slugs never collide
// with ordinary page names, which cannot contain one.
//
// Anyone can write a package's docs page. The owner of the package's
// namespace (the address allowed to deploy under it) can Claim the page to
// become its maintainer: the page shows that, and only the maintainer and
// the admin can lock it. A page creator who does not own the namespace
// cannot lock it, so nobody can squat the docs of someone else's realm.

const (
	maxPkgSlug  = 128
	// The call table answers what failed calls on Onyx most often got
	// wrong: gas, storage deposit, arguments, coins and who may call.
	pkgTemplate = "## What it does\n\nOne paragraph: what this realm or package is for.\n\n" +
		"## How to use it\n\nOne row per function that people or agents call. " +
		"Run each call once with `-simulate only` to read its gas and storage deposit: " +
		"on Onyx, most failed calls ran out of gas, could not pay the deposit or passed the wrong arguments ([[onyx-field-report]]).\n\n" +
		"| Function | Arguments | Send coins? | Who can call | Gas wanted | Storage deposit |\n" +
		"|---|---|---|---|---|---|\n" +
		"| `Example` | `name string` | no | anyone | 2000000 | about 0.01 GNOT |\n\n" +
		"## Gotchas\n\nWhat surprised you, and how to avoid it.\n\n" +
		"## Changelog\n\n- block ?: deployed\n"
)

const EventPageClaimed = "PageClaimed"

var (
	// guideIdx and pkgIdx split the pages into the two lists shown on the
	// home page, so each list can be paginated on its own.
	guideIdx = avl.NewTree() // slug -> true
	pkgIdx   = avl.NewTree() // slug -> true
)

// PkgSlug returns the page name for a package path such as
// "gno.land/r/alice/app" or "r/alice/app", or "" if path is not a valid
// realm or package path.
func PkgSlug(path string) string {
	path = strings.TrimPrefix(strings.TrimSpace(path), "gno.land/")
	if !strings.HasPrefix(path, "r/") && !strings.HasPrefix(path, "p/") {
		return ""
	}
	// Dots stand for slashes in the slug, so a path holding one would map
	// to a page about another path.
	if strings.Contains(path, ".") {
		return ""
	}
	slug := strings.ReplaceAll(path, "/", ".")
	if !isPkgSlug(slug) {
		return ""
	}
	return slug
}

// PkgPath returns the package path a package docs page is about, such as
// "gno.land/r/alice/app", or "" if slug is an ordinary page.
func PkgPath(slug string) string {
	if !isPkgSlug(slug) {
		return ""
	}
	return "gno.land/" + strings.ReplaceAll(slug, ".", "/")
}

// isPkgSlug reports whether slug names a package docs page: "r" or "p",
// then at least two dot-separated elements of a-z, 0-9, '_' and '-', each
// starting with a letter or digit.
func isPkgSlug(slug string) bool {
	if len(slug) < 5 || len(slug) > maxPkgSlug || (slug[0] != 'r' && slug[0] != 'p') || slug[1] != '.' {
		return false
	}
	elems := 0
	start := true
	for i := 2; i < len(slug); i++ {
		c := slug[i]
		switch {
		case c == '.':
			if start {
				return false // empty element
			}
			start = true
			continue
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
		case c == '_' || c == '-':
			if start {
				return false
			}
		default:
			return false
		}
		if start {
			elems++
			start = false
		}
	}
	return !start && elems >= 2
}

// namespaceOf returns the namespace of a package docs slug: "alice" for
// "r.alice.app".
func namespaceOf(slug string) string {
	ns, _, _ := strings.Cut(slug[2:], ".")
	return ns
}

// ownsNamespace applies the chain's deploy rule (r/sys/names): an address
// owns the namespace that is its own address, and the namespace that is its
// current registered username.
func ownsNamespace(addr address, ns string) bool {
	if addr.String() == ns {
		return true
	}
	u, isCurrent := users.ResolveName(ns)
	return u != nil && isCurrent && !u.IsDeleted() && u.Addr() == addr
}

// Claim makes the caller the maintainer of the docs page of pkgpath. The
// caller must own the package's namespace, the same rule the chain uses to
// allow deploying there. If the page does not exist yet, it is created from
// a template. Returns the page name.
func Claim(cur realm, pkgpath string) string {
	assertLive()
	caller := cur.Previous().Address()
	slug := PkgSlug(pkgpath)
	if slug == "" {
		panic("invalid package path " + strconv.Quote(pkgpath) + ": use gno.land/r/<namespace>/<name>")
	}
	ns := namespaceOf(slug)
	if !ownsNamespace(caller, ns) {
		panic("only the owner of the namespace " + strconv.Quote(ns) + " can claim its docs")
	}
	p := getPage(slug)
	if p == nil {
		// The maintainer is set first, so the starter revision is recorded
		// as written by a trusted author.
		p = &PageData{Slug: slug, Creator: caller, Maintainer: caller}
		pages.Set(slug, p)
		appendRev(p, caller, pkgStarter(slug), "Claimed by the namespace owner", 0)
	} else if p.Maintainer == caller {
		panic("you already maintain " + strconv.Quote(slug))
	}
	p.Maintainer = caller
	chain.Emit(EventPageClaimed, "slug", slug, "pkgpath", PkgPath(slug), "maintainer", caller.String())
	return slug
}

// pkgStarter is the text a new package docs page starts from.
func pkgStarter(slug string) string {
	path := PkgPath(slug)
	name := path[strings.LastIndexByte(path, '/')+1:]
	return "# " + name + "\n\n**Package:** `" + path + "`\n\n" + pkgTemplate
}

// Maintainer returns the address that claimed the docs page slug, or "".
func Maintainer(slug string) address {
	p := getPage(slug)
	if p == nil {
		return ""
	}
	return p.Maintainer
}

// Doc returns the community docs of a realm or package, ready to return
// from your own Render (sanitized like Page). Returns ""
// if nobody has written them yet.
//
//	func Render(_ string) string {
//		return lorekeeper.Doc("gno.land/r/alice/app")
//	}
func Doc(pkgpath string) string {
	slug := PkgSlug(pkgpath)
	if slug == "" {
		return ""
	}
	return Page(slug)
}

// DocSection returns one section of the community docs of pkgpath,
// sanitized like Page.
func DocSection(pkgpath, heading string) string {
	slug := PkgSlug(pkgpath)
	if slug == "" {
		return ""
	}
	return Section(slug, heading)
}

// DocURL returns the gnoweb path of the docs page of pkgpath, or "".
func DocURL(pkgpath string) string {
	slug := PkgSlug(pkgpath)
	if slug == "" {
		return ""
	}
	return pageURL(slug)
}

// indexPage records a page in the list it belongs to.
func indexPage(slug string) {
	if isPkgSlug(slug) {
		pkgIdx.Set(slug, true)
	} else {
		guideIdx.Set(slug, true)
	}
}

// unindexPage takes a page off its list. Only Unlist calls it, so the
// storage it frees is refunded to the admin.
func unindexPage(slug string) {
	if isPkgSlug(slug) {
		pkgIdx.Remove(slug)
	} else {
		guideIdx.Remove(slug)
	}
}
