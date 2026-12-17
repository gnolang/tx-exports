// Package home is the front page of Bob, a UI kit for gno.land realm pages.
// gnoweb links a namespace's page to its home realm, so this is where a
// visitor arriving at the namespace learns what Bob is and where each part
// lives.
//
// The page is fixed except for one list: the owner can add a link to a
// new Bob package or page with AddLink and take it away with RemoveLink.
// That is the only thing the owner can change, and nothing here holds
// coins or tokens.
package home

import (
	"strings"
)

// owner may add and remove links. It is written here, not taken from the
// caller in init: on gnoland-1 a package is enabled after review, and init
// runs then, not when it is sent.
const owner = address("g1x4z24q2v95kct7yf7ez8g5kkysl58tnkez2gc9")

const (
	galleryPath = "gno.land/r/nym-bobkit001/gallery/v1"
	diagramsURL = "/r/nym-bobkit001/diagrams/v0"
	bricksPath  = "gno.land/r/nym-bobkit001/bricks/v1"
	repoURL     = "https://github.com/gnopulse/bob"
	testnetURL  = "https://onyx.testnets.gno.land/r/nym-bobkit001/gallery/v1"

	maxLinks    = 20
	maxTitleLen = 60
	maxNoteLen  = 200
)

// Link is an entry the owner added: a new package or page.
type Link struct {
	Title string
	Href  string // a path on this site, such as /r/name/app/v0
	Note  string
}

var links []Link

var pkgPath string

func init(cur realm) {
	pkgPath = cur.PkgPath()
}

// AddLink adds a link at the top of the "New" list. Only the owner can
// call it. href must be a path on this site, starting with /r/ or /p/.
func AddLink(cur realm, title, href, note string) {
	assertOwner(cur)
	title, href, note = strings.TrimSpace(title), strings.TrimSpace(href), strings.TrimSpace(note)
	switch {
	case title == "" || len(title) > maxTitleLen:
		panic("home: the title must be 1 to 60 bytes")
	case len(note) > maxNoteLen:
		panic("home: the note must be at most 200 bytes")
	case !validHref(href):
		panic("home: href must be a path on this site, starting with /r/ or /p/")
	case indexOf(href) >= 0:
		panic("home: that link is already listed")
	case len(links) >= maxLinks:
		panic("home: the list is full; remove a link first")
	}
	links = append([]Link{{Title: title, Href: href, Note: note}}, links...)
}

// RemoveLink takes the link with this href off the list. Only the owner
// can call it.
func RemoveLink(cur realm, href string) {
	assertOwner(cur)
	i := indexOf(strings.TrimSpace(href))
	if i < 0 {
		panic("home: no such link")
	}
	links = append(links[:i:i], links[i+1:]...)
}

// Links returns the owner's list, newest first.
func Links() []Link {
	return append([]Link(nil), links...)
}

func assertOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("home: only the owner can change the list")
	}
}

func indexOf(href string) int {
	for i, l := range links {
		if l.Href == href {
			return i
		}
	}
	return -1
}

func validHref(href string) bool {
	if !strings.HasPrefix(href, "/r/") && !strings.HasPrefix(href, "/p/") {
		return false
	}
	if len(href) > 200 || strings.Contains(href, "//") {
		return false
	}
	for _, c := range href {
		ok := c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || strings.ContainsRune("/_-.:$?=&", c)
		if !ok {
			return false
		}
	}
	return true
}
