// Package signpost is a link-in-bio service for Gno.land.
//
// Anyone claims a handle with one transaction and gets a page at
// /r/.../signpost:<handle>, drawn directly in gnoweb: a themed card with
// a unique gnome avatar, link buttons, cheers, GNOT tips that go straight
// to the owner, and a guestbook.
//
// Other realms can use Signpost as a name service: HandleOf, OwnerOf,
// ProfileOf and AvatarOf turn a g1 address into a human name and face.
package signpost

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/linkcard/v1"
)

// Limits. They keep pages readable and storage deposits small.
const (
	MinHandleLen   = 3
	MaxHandleLen   = 24
	MaxNameLen     = 40
	MaxBioLen      = 160
	MaxLabelLen    = 48
	MaxLinks       = 12
	MaxSeedLen     = 32
	MaxMessageLen  = 140
	MaxNoteLen     = 80
	MaxGuestbook   = 50 // entries kept per page, oldest dropped first
	MaxTipsKept    = 10 // recent tips shown per page
	DirectoryPage  = 20 // pages listed per directory page
	MinTipUgnot    = 1000
	SignCooldown   = 3 // blocks between two signatures by the same author on one page
	RecentOnHome   = 8
	TopOnHome      = 5
	maxRenderScan  = 2000 // upper bound on pages scanned while rendering rankings
	ugnot          = "ugnot"
	defaultSignTxt = "Cheers from the tavern!"
)

// reserved handles collide with Render routes or could impersonate the service.
var reserved = []string{
	"about", "admin", "api", "directory", "explore", "gno", "gnoland",
	"gnome", "help", "home", "new", "official", "owner", "root",
	"signpost", "support", "system", "themes", "top",
}

type link struct {
	Label string
	URL   string
}

type entry struct {
	Author  address
	Message string
	Height  int64
	Time    time.Time
}

type tip struct {
	From   address
	Amount int64
	Note   string
	Time   time.Time
}

type page struct {
	Handle     string
	Owner      address
	Name       string
	Bio        string
	AvatarSeed string
	Theme      string
	Links      []link
	Cheers     int
	cheerers   *avl.Tree // address string -> true
	TipTotal   int64
	TipCount   int
	Tips       []tip   // newest last, at most MaxTipsKept
	Guestbook  []entry // newest last, at most MaxGuestbook
	Signatures int
	lastSign   *avl.Tree // address string -> height of last signature
	Hidden     bool
	Seq        int
	Created    time.Time
	Updated    time.Time
}

var (
	pages  = avl.NewTree() // handle -> *page
	owners = avl.NewTree() // owner address string -> handle
	recent = avl.NewTree() // zero-padded sequence -> handle, for newest-first lists
	seq    int

	totalCheers     int
	totalSignatures int
	totalTips       int
	totalTipUgnot   int64
	totalReleased   int
)

// checkHandle returns a reason when h cannot be a handle.
func checkHandle(h string) string {
	if len(h) < MinHandleLen || len(h) > MaxHandleLen {
		return "handle must be 3 to 24 characters"
	}
	if h[0] < 'a' || h[0] > 'z' {
		return "handle must start with a lowercase letter"
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok {
			return "handle may only use lowercase letters, digits, - and _"
		}
	}
	if strings.HasSuffix(h, "-") || strings.HasSuffix(h, "_") {
		return "handle cannot end with - or _"
	}
	for _, r := range reserved {
		if h == r {
			return "handle \"" + h + "\" is reserved"
		}
	}
	return ""
}

func checkLen(what, s string, max int) {
	if n := len([]rune(s)); n > max {
		panic(what + " is too long: " + itoa(n) + " characters, the limit is " + itoa(max))
	}
}

// clean trims spaces and collapses line breaks so stored text renders on one line.
func clean(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\t", " ")
	return strings.TrimSpace(s)
}

func getPage(handle string) *page {
	v := pages.Get(handle)
	if v == nil {
		return nil
	}
	return v.(*page)
}

func mustGetPage(handle string) *page {
	p := getPage(strings.ToLower(strings.TrimSpace(handle)))
	if p == nil {
		panic("no page called \"" + handle + "\"")
	}
	return p
}

// pageOf returns the page owned by addr, or nil.
func pageOf(addr address) *page {
	v := owners.Get(addr.String())
	if v == nil {
		return nil
	}
	return getPage(v.(string))
}

func mustOwnPage(addr address) *page {
	p := pageOf(addr)
	if p == nil {
		panic("you do not have a Signpost page yet: call Register first")
	}
	return p
}

func seqKey(n int) string {
	s := itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func checkLink(label, url string) (string, string) {
	label = clean(label)
	url = strings.TrimSpace(url)
	if label == "" {
		panic("link label is empty")
	}
	checkLen("link label", label, MaxLabelLen)
	if ok, reason := linkcard.CheckURL(url); !ok {
		panic(reason)
	}
	return label, url
}

func itoa(n int) string { return strconv.Itoa(n) }
