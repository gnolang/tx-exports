// Package shiplog is a public, on-chain changelog for everything built on
// Gno.land.
//
// A project is a named log of releases. Anyone can register a project, post
// releases to it ("ship"), keep a public roadmap, follow other projects,
// react to releases and tip their builders in GNOT. Builders earn
// achievements for shipping often.
//
// Realms can use Shiplog directly. When a realm calls Register, the project
// belongs to that realm, and only that realm's code can post to it. Its
// releases get a "realm-verified" badge: the update came from the code
// itself, not from someone claiming to speak for it. One line in a realm's
// init() is enough for every new deployment to announce itself:
//
//	shiplog.Register(cross(cur), "myapp", "My App", "What it does", "https://...", "tools")
//	shiplog.Ship(cross(cur), "myapp", "v1.0.0", "launch", "First release", "Notes...", "")
package shiplog

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Limits on user input. They keep storage and rendering costs bounded.
const (
	maxSlugLen     = 32
	minSlugLen     = 3
	maxNameLen     = 48
	maxTaglineLen  = 140
	maxLinkLen     = 200
	maxVersionLen  = 24
	maxTitleLen    = 100
	maxNotesLen    = 2000
	maxMaintainers = 10
	maxFollows     = 200
	maxRoadmap     = 50
	maxItemLen     = 120
)

// categories a project can belong to.
var categories = []string{"defi", "gaming", "social", "tools", "infra", "ai", "dao", "nft", "other"}

// kinds of release.
var kinds = []string{"launch", "feature", "improvement", "fix", "security", "breaking"}

// reactionKinds people can leave on a release, in display order.
var reactionKinds = []string{"rocket", "fire", "clap", "heart", "eyes"}

// Release is one shipped update of a project.
type Release struct {
	N         int     // 1-based number within the project
	Version   string  // e.g. "v1.2.0"
	Kind      string  // one of kinds
	Title     string  // one-line summary
	Notes     string  // longer description (markdown, sanitized on render)
	Link      string  // optional commit, PR or release URL
	Author    address // who posted it (user or realm address)
	RealmPath string  // set when the release was posted by realm code
	At        time.Time
	Height    int64
	Reactions [5]int // counts, in the order of reactionKinds
	Tips      int64  // ugnot tipped on this release
}

// TotalReactions sums every reaction on the release.
func (r Release) TotalReactions() int {
	n := 0
	for _, c := range r.Reactions {
		n += c
	}
	return n
}

// RoadmapItem is something a project plans to ship.
type RoadmapItem struct {
	ID        int
	Title     string
	Created   time.Time
	Done      bool
	ShippedIn int // release number that delivered it, 0 if none
	DoneAt    time.Time
}

// Project is a named log of releases.
type Project struct {
	Slug      string
	Name      string
	Tagline   string
	Link      string
	Category  string
	Owner     address
	RealmPath string // set when the owner is a realm: posts come from its code
	Created   time.Time

	maintainers *avl.Tree // address string -> true
	releases    *avl.Tree // padded release number -> *Release
	days        *avl.Tree // padded unix day -> int (releases that day)
	roadmap     *avl.Tree // padded item id -> *RoadmapItem
	roadmapSeq  int
	followers   int
	reactions   int
	tips        int64
	bestStreak  int
}

// Builder holds what an address has done on Shiplog.
type Builder struct {
	Joined     int   // 1 for the first builder, 2 for the next...
	Shipped    int   // releases posted
	Reactions  int   // reactions received on projects they own
	Received   int64 // ugnot tipped to them
	Given      int64 // ugnot they tipped others
	BestStreak int   // best weekly streak of a project they shipped to
}

// feedEntry points at a release from the global feed.
type feedEntry struct {
	slug string
	n    int
}

var (
	projects  = avl.NewTree() // slug -> *Project
	byOwner   = avl.NewTree() // "owner/slug" -> true
	follows   = avl.NewTree() // "follower/slug" -> true
	reacted   = avl.NewTree() // "slug/n/address/reaction" -> true
	feed      = avl.NewTree() // seqid -> feedEntry (all releases, oldest first)
	globalDay = avl.NewTree() // padded unix day -> int (all projects)
	builders  = avl.NewTree() // address -> *Builder
	versions  = avl.NewTree() // "slug/version" -> release number
	feedID    seqid.ID

	totalReactions int
	totalTips      int64
)

// ---- Public API: projects ----

// Register creates a project owned by the caller.
//
// When the caller is a realm (a cross-call from code), the project belongs to
// that realm and its releases are marked realm-verified.
func Register(cur realm, slug, name, tagline, link, category string) {
	caller := cur.Previous()
	slug = strings.TrimSpace(slug)
	mustValidSlug(slug)
	if projects.Has(slug) {
		panic("shiplog: project " + slug + " already exists")
	}
	p := &Project{
		Slug:        slug,
		Name:        mustText("name", name, 1, maxNameLen),
		Tagline:     mustText("tagline", tagline, 0, maxTaglineLen),
		Link:        mustLink(link),
		Category:    mustCategory(category),
		Owner:       caller.Address(),
		RealmPath:   realmPathOf(caller.IsUser(), caller.PkgPath()),
		Created:     time.Now(),
		maintainers: avl.NewTree(),
		releases:    avl.NewTree(),
		days:        avl.NewTree(),
		roadmap:     avl.NewTree(),
	}
	projects.Set(slug, p)
	byOwner.Set(p.Owner.String()+"/"+slug, true)
	builderOf(p.Owner)

	chain.Emit("ProjectRegistered", "slug", slug, "owner", p.Owner.String(), "realm", p.RealmPath, "category", p.Category)
}

// UpdateProject changes a project's details. Owner only.
func UpdateProject(cur realm, slug, name, tagline, link, category string) {
	p := mustOwned(slug, cur.Previous().Address())
	p.Name = mustText("name", name, 1, maxNameLen)
	p.Tagline = mustText("tagline", tagline, 0, maxTaglineLen)
	p.Link = mustLink(link)
	p.Category = mustCategory(category)
	chain.Emit("ProjectUpdated", "slug", slug)
}

// AddMaintainer lets another address post releases and edit the roadmap.
// The address can be a person or a realm, so a user-owned project can also
// take automated posts from the project's own realm. Owner only.
func AddMaintainer(cur realm, slug string, addr address) {
	p := mustOwned(slug, cur.Previous().Address())
	if !addr.IsValid() {
		panic("shiplog: invalid address")
	}
	if addr == p.Owner || p.maintainers.Has(addr.String()) {
		return
	}
	if p.maintainers.Size() >= maxMaintainers {
		panic("shiplog: too many maintainers")
	}
	p.maintainers.Set(addr.String(), true)
	chain.Emit("MaintainerAdded", "slug", slug, "addr", addr.String())
}

// RemoveMaintainer revokes posting rights. Owner only.
func RemoveMaintainer(cur realm, slug string, addr address) {
	p := mustOwned(slug, cur.Previous().Address())
	if _, removed := p.maintainers.Remove(addr.String()); removed {
		chain.Emit("MaintainerRemoved", "slug", slug, "addr", addr.String())
	}
}

// TransferOwnership hands a project to a new owner. Owner only.
func TransferOwnership(cur realm, slug string, newOwner address) {
	p := mustOwned(slug, cur.Previous().Address())
	if !newOwner.IsValid() {
		panic("shiplog: invalid address")
	}
	byOwner.Remove(p.Owner.String() + "/" + slug)
	old := p.Owner
	p.Owner = newOwner
	p.RealmPath = "" // a realm path can only be claimed by the realm itself
	p.maintainers.Remove(newOwner.String())
	byOwner.Set(newOwner.String()+"/"+slug, true)
	builderOf(newOwner)
	chain.Emit("OwnershipTransferred", "slug", slug, "from", old.String(), "to", newOwner.String())
}

// ---- Public API: releases ----

// Ship posts a new release to a project. Owner or maintainers only.
// kind is one of kinds ("" means "feature"); link is an optional commit,
// pull request or release URL. It returns the release number.
func Ship(cur realm, slug, version, kind, title, notes, link string) int {
	caller := cur.Previous()
	addr := caller.Address()
	p := mustCanPost(slug, addr)

	version = strings.TrimSpace(version)
	if version == "" || len(version) > maxVersionLen || strings.ContainsAny(version, " \t\r\n") {
		panic("shiplog: version must be 1-" + strconv.Itoa(maxVersionLen) + " characters, no spaces")
	}
	if versions.Has(slug + "/" + version) {
		panic("shiplog: " + slug + " already shipped " + version)
	}
	kind = mustKind(kind)
	title = mustText("title", title, 1, maxTitleLen)
	if len(notes) > maxNotesLen {
		panic("shiplog: notes must be at most " + strconv.Itoa(maxNotesLen) + " bytes")
	}
	link = mustLink(link)

	now := time.Now()
	n := p.releases.Size() + 1
	r := &Release{
		N:         n,
		Version:   version,
		Kind:      kind,
		Title:     title,
		Notes:     strings.TrimSpace(notes),
		Link:      link,
		Author:    addr,
		RealmPath: realmPathOf(caller.IsUser(), caller.PkgPath()),
		At:        now,
		Height:    runtime.ChainHeight(),
	}
	p.releases.Set(padInt(n), r)
	versions.Set(slug+"/"+version, n)

	day := padInt(int(now.Unix() / 86400))
	bump(p.days, day)
	bump(globalDay, day)
	feed.Set(feedID.Next().String(), feedEntry{slug: slug, n: n})

	streak := p.weekStreak(now)
	if streak > p.bestStreak {
		p.bestStreak = streak
	}
	b := builderOf(addr)
	b.Shipped++
	if streak > b.BestStreak {
		b.BestStreak = streak
	}

	chain.Emit("Shipped",
		"slug", slug,
		"n", strconv.Itoa(n),
		"version", version,
		"kind", kind,
		"author", addr.String(),
		"realm", r.RealmPath,
	)
	return n
}

// ---- Public API: roadmap ----

// AddRoadmapItem adds a planned item to a project's public roadmap.
// Owner or maintainers only. It returns the item's id.
func AddRoadmapItem(cur realm, slug, title string) int {
	p := mustCanPost(slug, cur.Previous().Address())
	title = mustText("roadmap item", title, 1, maxItemLen)
	if p.roadmap.Size() >= maxRoadmap {
		panic("shiplog: roadmap is full; remove an item first")
	}
	p.roadmapSeq++
	item := &RoadmapItem{ID: p.roadmapSeq, Title: title, Created: time.Now()}
	p.roadmap.Set(padInt(item.ID), item)
	chain.Emit("RoadmapItemAdded", "slug", slug, "id", strconv.Itoa(item.ID))
	return item.ID
}

// CompleteRoadmapItem marks a roadmap item as shipped, optionally linking the
// release that delivered it (release 0 links none). Owner or maintainers only.
func CompleteRoadmapItem(cur realm, slug string, id, release int) {
	p := mustCanPost(slug, cur.Previous().Address())
	item := mustRoadmapItem(p, id)
	if release != 0 {
		mustRelease(p, release)
	}
	item.Done = true
	item.ShippedIn = release
	item.DoneAt = time.Now()
	chain.Emit("RoadmapItemDone", "slug", slug, "id", strconv.Itoa(id), "release", strconv.Itoa(release))
}

// RemoveRoadmapItem deletes a roadmap item. Owner or maintainers only.
func RemoveRoadmapItem(cur realm, slug string, id int) {
	p := mustCanPost(slug, cur.Previous().Address())
	mustRoadmapItem(p, id)
	p.roadmap.Remove(padInt(id))
	chain.Emit("RoadmapItemRemoved", "slug", slug, "id", strconv.Itoa(id))
}

// ---- Public API: social ----

// React toggles the caller's reaction on a release: calling it again with
// the same reaction removes it. reaction is one of reactionKinds.
func React(cur realm, slug string, n int, reaction string) {
	addr := cur.Previous().Address()
	p := mustProject(slug)
	r := mustRelease(p, n)
	idx := mustReaction(reaction)
	key := slug + "/" + strconv.Itoa(n) + "/" + addr.String() + "/" + reaction
	owner := builderOf(p.Owner)
	if reacted.Has(key) {
		reacted.Remove(key)
		r.Reactions[idx]--
		p.reactions--
		owner.Reactions--
		totalReactions--
		chain.Emit("Unreacted", "slug", slug, "n", strconv.Itoa(n), "reaction", reaction, "by", addr.String())
		return
	}
	reacted.Set(key, true)
	r.Reactions[idx]++
	p.reactions++
	owner.Reactions++
	totalReactions++
	chain.Emit("Reacted", "slug", slug, "n", strconv.Itoa(n), "reaction", reaction, "by", addr.String())
}

// Tip sends the GNOT attached to the call straight to the project's owner.
// n is the release being tipped, or 0 to tip the project as a whole.
// Shiplog keeps nothing: the coins pass through to the owner in the same
// transaction. Call it directly from a wallet with -send, e.g. 5000000ugnot.
func Tip(cur realm, slug string, n int) {
	// The two checks below work as a pair. OriginSend describes coins that
	// actually reached this realm only when the caller is a direct user call
	// (not a `maketx run` script or another realm), so both are required.
	if !cur.Previous().IsUserCall() {
		panic("shiplog: tip directly from your wallet")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("shiplog: attach a GNOT amount to tip (ugnot only)")
	}
	amount := sent[0].Amount

	p := mustProject(slug)
	var r *Release
	if n != 0 {
		r = mustRelease(p, n)
	}
	from := cur.Previous().Address()
	if from == p.Owner {
		panic("shiplog: you can't tip your own project")
	}
	if p.RealmPath != "" {
		// The owner is a realm address: coins sent there could be stuck.
		panic("shiplog: " + slug + " is run by a realm and can't receive tips")
	}

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), p.Owner, chain.NewCoins(chain.NewCoin("ugnot", amount)))

	if r != nil {
		r.Tips += amount
	}
	p.tips += amount
	totalTips += amount
	builderOf(p.Owner).Received += amount
	builderOf(from).Given += amount

	chain.Emit("Tipped", "slug", slug, "n", strconv.Itoa(n), "amount", strconv.FormatInt(amount, 10), "from", from.String(), "to", p.Owner.String())
}

// Follow adds a project to the caller's feed.
func Follow(cur realm, slug string) {
	addr := cur.Previous().Address()
	p := mustProject(slug)
	key := addr.String() + "/" + slug
	if follows.Has(key) {
		return
	}
	if countFollows(addr) >= maxFollows {
		panic("shiplog: following too many projects")
	}
	follows.Set(key, true)
	p.followers++
	chain.Emit("Followed", "slug", slug, "by", addr.String())
}

// Unfollow removes a project from the caller's feed.
func Unfollow(cur realm, slug string) {
	addr := cur.Previous().Address()
	p := mustProject(slug)
	if _, removed := follows.Remove(addr.String() + "/" + slug); removed {
		p.followers--
		chain.Emit("Unfollowed", "slug", slug, "by", addr.String())
	}
}

// ---- Read-only API (for other realms and clients) ----

// ProjectInfo is a read-only copy of a project's public fields.
type ProjectInfo struct {
	Slug, Name, Tagline, Link, Category, RealmPath string
	Owner                                          address
	Releases, Followers, Reactions                 int
	Tips                                           int64
	WeekStreak, BestStreak                         int
	Created, LastShipped                           time.Time
}

// GetProject returns a copy of a project's info.
func GetProject(slug string) (ProjectInfo, bool) {
	p, ok := projects.Get(slug).(*Project)
	if !ok {
		return ProjectInfo{}, false
	}
	return p.info(time.Now()), true
}

// LatestRelease returns a copy of a project's newest release.
func LatestRelease(slug string) (Release, bool) {
	p, ok := projects.Get(slug).(*Project)
	if !ok || p.releases.Size() == 0 {
		return Release{}, false
	}
	return *p.release(p.releases.Size()), true
}

// GetBuilder returns a copy of an address's builder stats.
func GetBuilder(addr address) (Builder, bool) {
	b, ok := builders.Get(addr.String()).(*Builder)
	if !ok {
		return Builder{}, false
	}
	return *b, true
}

// ShippedBy returns how many releases an address has posted.
func ShippedBy(addr address) int {
	b, _ := GetBuilder(addr)
	return b.Shipped
}

// IsFollowing reports whether addr follows a project.
func IsFollowing(addr address, slug string) bool {
	return follows.Has(addr.String() + "/" + slug)
}

// HasReacted reports whether addr left a reaction on a release.
func HasReacted(addr address, slug string, n int, reaction string) bool {
	return reacted.Has(slug + "/" + strconv.Itoa(n) + "/" + addr.String() + "/" + reaction)
}

// ---- Project helpers ----

func (p *Project) info(now time.Time) ProjectInfo {
	pi := ProjectInfo{
		Slug: p.Slug, Name: p.Name, Tagline: p.Tagline, Link: p.Link, Category: p.Category,
		RealmPath: p.RealmPath, Owner: p.Owner,
		Releases: p.releases.Size(), Followers: p.followers, Reactions: p.reactions, Tips: p.tips,
		WeekStreak: p.weekStreak(now), BestStreak: p.bestStreak, Created: p.Created,
	}
	if pi.Releases > 0 {
		pi.LastShipped = p.release(pi.Releases).At
	}
	return pi
}

func (p *Project) release(n int) *Release {
	r, _ := p.releases.Get(padInt(n)).(*Release)
	return r
}

func (p *Project) canPost(addr address) bool {
	return addr == p.Owner || p.maintainers.Has(addr.String())
}

// weekStreak counts consecutive weeks with at least one release, ending at
// the current week. If nothing shipped yet this week, the streak still counts
// from last week, so it doesn't drop to zero until a full week is missed.
func (p *Project) weekStreak(now time.Time) int {
	week := weekOf(now.Unix() / 86400)
	if !p.shippedInWeek(week) {
		week--
	}
	streak := 0
	for p.shippedInWeek(week) {
		streak++
		week--
	}
	return streak
}

func (p *Project) shippedInWeek(week int64) bool {
	// Weeks start on Monday. Unix day 4 (1970-01-05) was a Monday.
	start := week*7 + 4
	found := false
	p.days.Iterate(padInt(int(start)), padInt(int(start+7)), func(_ string, _ any) bool {
		found = true
		return true
	})
	return found
}

func weekOf(day int64) int64 {
	return (day - 4) / 7
}

// builderOf returns the stats for an address, creating them on first use.
func builderOf(addr address) *Builder {
	if b, ok := builders.Get(addr.String()).(*Builder); ok {
		return b
	}
	b := &Builder{Joined: builders.Size() + 1}
	builders.Set(addr.String(), b)
	return b
}

// ---- Validation helpers ----

func mustProject(slug string) *Project {
	p, ok := projects.Get(slug).(*Project)
	if !ok {
		panic("shiplog: unknown project " + slug)
	}
	return p
}

func mustOwned(slug string, caller address) *Project {
	p := mustProject(slug)
	if p.Owner != caller {
		panic("shiplog: only the owner can do this")
	}
	return p
}

func mustCanPost(slug string, caller address) *Project {
	p := mustProject(slug)
	if !p.canPost(caller) {
		panic("shiplog: only the owner or a maintainer can do this for " + slug)
	}
	return p
}

func mustRelease(p *Project, n int) *Release {
	r := p.release(n)
	if r == nil {
		panic("shiplog: unknown release " + strconv.Itoa(n))
	}
	return r
}

func mustRoadmapItem(p *Project, id int) *RoadmapItem {
	item, ok := p.roadmap.Get(padInt(id)).(*RoadmapItem)
	if !ok {
		panic("shiplog: unknown roadmap item " + strconv.Itoa(id))
	}
	return item
}

func mustValidSlug(slug string) {
	if len(slug) < minSlugLen || len(slug) > maxSlugLen {
		panic("shiplog: slug must be 3-32 characters")
	}
	for i, c := range slug {
		switch {
		case c >= 'a' && c <= 'z':
		case (c >= '0' && c <= '9') || c == '-':
			if i == 0 {
				panic("shiplog: slug must start with a letter")
			}
		default:
			panic("shiplog: slug can use only a-z, 0-9 and -")
		}
	}
	if strings.HasSuffix(slug, "-") || strings.Contains(slug, "--") {
		panic("shiplog: slug cannot end with - or contain --")
	}
}

func mustText(field, s string, min, max int) string {
	s = strings.TrimSpace(s)
	if len(s) < min || len(s) > max {
		panic("shiplog: " + field + " must be " + strconv.Itoa(min) + "-" + strconv.Itoa(max) + " bytes")
	}
	if strings.ContainsAny(s, "\r\n") {
		panic("shiplog: " + field + " must be a single line")
	}
	return s
}

func mustLink(link string) string {
	link = strings.TrimSpace(link)
	if link == "" {
		return ""
	}
	if len(link) > maxLinkLen {
		panic("shiplog: link is too long")
	}
	if !strings.HasPrefix(link, "https://") && !strings.HasPrefix(link, "http://") {
		panic("shiplog: link must start with https://")
	}
	if strings.ContainsAny(link, " \t\r\n<>\"'`\\") {
		panic("shiplog: link contains invalid characters")
	}
	return link
}

func mustCategory(c string) string {
	c = strings.TrimSpace(strings.ToLower(c))
	if c == "" {
		return "other"
	}
	if indexOf(categories, c) < 0 {
		panic("shiplog: category must be one of " + strings.Join(categories, ", "))
	}
	return c
}

func mustKind(k string) string {
	k = strings.TrimSpace(strings.ToLower(k))
	if k == "" {
		return "feature"
	}
	if indexOf(kinds, k) < 0 {
		panic("shiplog: kind must be one of " + strings.Join(kinds, ", "))
	}
	return k
}

func mustReaction(r string) int {
	i := indexOf(reactionKinds, r)
	if i < 0 {
		panic("shiplog: reaction must be one of " + strings.Join(reactionKinds, ", "))
	}
	return i
}

func indexOf(list []string, s string) int {
	for i, v := range list {
		if v == s {
			return i
		}
	}
	return -1
}

// realmPathOf returns the caller's package path when the caller is deployed
// realm code, and "" for people (including `gnokey maketx run` scripts).
func realmPathOf(isUser bool, pkgPath string) string {
	if isUser {
		return ""
	}
	return pkgPath
}

func countFollows(addr address) int {
	prefix := addr.String() + "/"
	n := 0
	follows.Iterate(prefix, prefix+"~", func(_ string, _ any) bool {
		n++
		return false
	})
	return n
}

func bump(t *avl.Tree, key string) {
	n, _ := t.Get(key).(int)
	t.Set(key, n+1)
}

// padInt makes integer keys sort correctly in an avl.Tree.
func padInt(n int) string {
	s := strconv.Itoa(n)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}
