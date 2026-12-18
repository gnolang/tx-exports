// Package croft is the host realm for Croft personal homepages.
// It manages page ownership, Croftfile validation and application,
// widget kind registration and trust tiers, and gnoweb rendering.
package croft

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/feed/v1"
	"gno.land/r/nym-croft001/guestbook/v1"
	"gno.land/r/nym-croft001/poll/v1"
	"gno.land/r/nym-croft001/rsvp/v1"
	"gno.land/r/nym-croft001/tipjar/v1"
)

var studioURL = "https://croft.incepture.dev"

const (
	realmPath         = "gno.land/r/nym-croft001/croft/v1"
	croftkitPkgPath   = "gno.land/p/nym-croft001/croftkit/v1"
	guestbookPkgPath  = "gno.land/r/nym-croft001/guestbook/v1"
	tipjarPkgPath     = "gno.land/r/nym-croft001/tipjar/v1"
	feedPkgPath       = "gno.land/r/nym-croft001/feed/v1"
	pollPkgPath       = "gno.land/r/nym-croft001/poll/v1"
	rsvpPkgPath       = "gno.land/r/nym-croft001/rsvp/v1"
	deployerAddr      = address("g12q0hsqt0pkmdmzrqjmmesqt0j4a6c6n2752gun")
	MaxPagesPerOwner  = 10
	MaxEditorsPerPage = 10
)

// Page is a Croft on-chain page owned by a single address with optional co-editors.
type Page struct {
	Handle       string
	Owner        address
	PendingOwner address  // set by OfferTransfer, cleared on AcceptTransfer
	Editors      avl.Tree // editor address string -> bool
	Type         string   // portfolio | project | event | community | campaign
	Tags         []string // discovery tags (<= croftkit.MaxTags)
	Title        string
	Theme        string
	Icon         string // optional bare emoji icon preceding page title
	AvatarURL    string // optional page-specific avatar (falls back to owner Profile.AvatarURL)
	CoverURL     string // optional https:// cover banner URL
	ButtonStyle  string // filled | outline
	Accent       string // green | blue | amber | coral | purple | neutral
	LinkColor    string // optional link color override (defaults to Accent)
	CardStyle    string // cards | compact
	WidgetEmojis string // off | on
	Slots        []croftkit.Slot
	Created      int64 // block height
	Updated      int64 // block height
	Hidden       bool  // true when unpublished by owner
}

// KindEntry describes a registered widget kind and its trust tier.
type KindEntry struct {
	Kind          string
	Tier          string // core | verified | community
	Source        string // package path that provides/registered it
	Description   string // validated snapshot of widget description at registration
	W             croftkit.Widget
	Disabled      bool // maintainer kill switch
	AllowMultiple bool // true if page builders may add this widget more than once per page
}

// Profile stores a user's optional display name and avatar across Croft.
// Users can set a profile without ever creating a portfolio or any page.
type Profile struct {
	DisplayName string
	AvatarURL   string // resolved preset URL or validated custom https:// URL
	Updated     int64
}

var (
	pages        avl.Tree // handle -> *Page
	byOwner      avl.Tree // owner address string -> primary handle string
	pagesByOwner avl.Tree // owner address string -> []string (all handles owned)
	profiles     avl.Tree // address string -> *Profile
	usernames    avl.Tree // lowercase Croft username -> owner address string
	kinds        avl.Tree // kind -> *KindEntry
	admins       avl.Tree // admin address string -> bool
	pageOrder                []string // handles in creation order
	customWidgetCountByOwner avl.Tree // owner address string -> int
)

func init() {
	admins.Set(deployerAddr.String(), true)
	teamWallets.Set(deployerAddr.String(), true)

	registerCoreWidget(croftkit.BioWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.LinksWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.HeroWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.ExperienceWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.ScheduleWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.ServicesWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.ShowcaseWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.RoadmapWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.FAQWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.CalloutWidget{}, croftkitPkgPath)
	registerCoreWidget(croftkit.CodeWidget{}, croftkitPkgPath)
	registerCoreWidget(guestbook.Widget(), guestbookPkgPath)
	registerCoreWidget(tipjar.Widget(), tipjarPkgPath)
	registerCoreWidget(tipjar.DonateWidget(), tipjarPkgPath)
	registerCoreWidget(feed.Widget(), feedPkgPath)
	registerCoreWidget(poll.Widget(), pollPkgPath)
	registerCoreWidget(rsvp.Widget(), rsvpPkgPath)
}

func registerCoreWidget(w croftkit.Widget, source string) {
	kinds.Set(w.Kind(), &KindEntry{
		Kind:   w.Kind(),
		Tier:        croftkit.TierCore,
		Source:      source,
		Description: strings.TrimSpace(w.Describe()),
		W:           w,
	})
}
