package signpost

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/linkcard/v1"
)

// admin can hide abusive pages from the public lists. It starts as the
// deployer, set in init.
var admin address

// selfPath is this realm's package path, e.g. "gno.land/r/x/signpost".
var selfPath string

// self builds transaction links that always target Signpost, even when a
// card is rendered inside another realm (see Embed).
var self txlink.Realm

// callerOf returns who called a crossing function. It first checks that
// cur is this realm's own frame, so a realm handle obtained elsewhere
// cannot be passed in to act as someone else.
func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("signpost: realm handle is not current")
	}
	return cur.Previous().Address()
}

func init(cur realm) {
	admin = cur.Previous().Address()
	selfPath = cur.PkgPath()
	self = txlink.Realm(selfPath)
}

// ---------------------------------------------------------------- pages

// Register claims handle for the caller and creates their page.
// Each address owns at most one page. name may be empty.
func Register(cur realm, handle, name string) {
	caller := callerOf(cur)
	if pageOf(caller) != nil {
		panic("you already have a page: @" + pageOf(caller).Handle)
	}
	handle = strings.TrimSpace(handle)
	if reason := checkHandle(handle); reason != "" {
		panic(reason)
	}
	if pages.Has(handle) {
		panic("@" + handle + " is taken, try another handle")
	}
	if reason := checkHandleOwner(handle, caller); reason != "" {
		panic(reason)
	}
	name = clean(name)
	checkLen("name", name, MaxNameLen)
	pname, pbio := profileDefaults(caller)
	if name == "" {
		name = linkcard.Truncate(clean(pname), MaxNameLen)
	}
	if name == "" {
		name = handle
	}
	seq++
	now := time.Now()
	p := &page{
		Handle:     handle,
		Owner:      caller,
		Name:       name,
		Bio:        linkcard.Truncate(clean(pbio), MaxBioLen),
		AvatarSeed: handle,
		Theme:      linkcard.DefaultTheme().Name,
		cheerers:   avl.NewTree(),
		lastSign:   avl.NewTree(),
		Seq:        seq,
		Created:    now,
		Updated:    now,
	}
	pages.Set(handle, p)
	owners.Set(caller.String(), handle)
	recent.Set(seqKey(seq), handle)
	chain.Emit("Register", "handle", handle, "owner", caller.String())
}

// SetProfile updates name, bio and theme in one transaction.
// Pass an empty theme to keep the current one.
func SetProfile(cur realm, name, bio, theme string) {
	p := mustOwnPage(callerOf(cur))
	setName(p, name)
	setBio(p, bio)
	if strings.TrimSpace(theme) != "" {
		setTheme(p, theme)
	}
	touch(p, "profile")
}

// SetName changes the display name on your page.
func SetName(cur realm, name string) {
	p := mustOwnPage(callerOf(cur))
	setName(p, name)
	touch(p, "name")
}

// SetBio changes the short text under your name (160 characters max).
func SetBio(cur realm, bio string) {
	p := mustOwnPage(callerOf(cur))
	setBio(p, bio)
	touch(p, "bio")
}

// SetTheme picks your page's colors. See the themes gallery for names.
func SetTheme(cur realm, theme string) {
	p := mustOwnPage(callerOf(cur))
	setTheme(p, theme)
	touch(p, "theme")
}

// SetAvatar rerolls your gnome: any word gives a different gnome.
func SetAvatar(cur realm, seed string) {
	p := mustOwnPage(callerOf(cur))
	seed = clean(seed)
	checkLen("avatar seed", seed, MaxSeedLen)
	if seed == "" {
		seed = p.Handle
	}
	p.AvatarSeed = seed
	touch(p, "avatar")
}

func setName(p *page, name string) {
	name = clean(name)
	checkLen("name", name, MaxNameLen)
	if name == "" {
		name = p.Handle
	}
	p.Name = name
}

func setBio(p *page, bio string) {
	bio = clean(bio)
	checkLen("bio", bio, MaxBioLen)
	p.Bio = bio
}

func setTheme(p *page, theme string) {
	theme = strings.ToLower(strings.TrimSpace(theme))
	if !linkcard.HasTheme(theme) {
		panic("unknown theme \"" + theme + "\": choose one of " + strings.Join(linkcard.ThemeNames(), ", "))
	}
	p.Theme = theme
}

func touch(p *page, what string) {
	p.Updated = time.Now()
	chain.Emit("Update", "handle", p.Handle, "field", what)
}

// ---------------------------------------------------------------- links

// AddLink appends a button to your page. url must start with https://,
// http://, mailto: or a gno.land path such as /r/... .
func AddLink(cur realm, label, url string) {
	p := mustOwnPage(callerOf(cur))
	if len(p.Links) >= MaxLinks {
		panic("a page holds at most 12 links: remove one first")
	}
	label, url = checkLink(label, url)
	p.Links = append(p.Links, link{Label: label, URL: url})
	touch(p, "links")
}

// UpdateLink replaces link number position (1 is the top link).
func UpdateLink(cur realm, position int, label, url string) {
	p := mustOwnPage(callerOf(cur))
	i := linkIndex(p, position)
	label, url = checkLink(label, url)
	p.Links[i] = link{Label: label, URL: url}
	touch(p, "links")
}

// RemoveLink deletes link number position (1 is the top link).
func RemoveLink(cur realm, position int) {
	p := mustOwnPage(callerOf(cur))
	i := linkIndex(p, position)
	links := make([]link, 0, len(p.Links)-1)
	links = append(links, p.Links[:i]...)
	links = append(links, p.Links[i+1:]...)
	p.Links = links
	touch(p, "links")
}

// MoveLink moves link number from to position to (1 is the top link).
func MoveLink(cur realm, from, to int) {
	p := mustOwnPage(callerOf(cur))
	i := linkIndex(p, from)
	j := linkIndex(p, to)
	if i == j {
		return
	}
	moved := p.Links[i]
	links := make([]link, 0, len(p.Links))
	for k, l := range p.Links {
		if k != i {
			links = append(links, l)
		}
	}
	// Insert at j in the list without the moved link.
	out := make([]link, 0, len(p.Links))
	out = append(out, links[:j]...)
	out = append(out, moved)
	out = append(out, links[j:]...)
	p.Links = out
	touch(p, "links")
}

func linkIndex(p *page, position int) int {
	if position < 1 || position > len(p.Links) {
		panic("there is no link number " + itoa(position) + ": your page has " + itoa(len(p.Links)) + " links")
	}
	return position - 1
}

// ---------------------------------------------------------------- social

// Cheer adds your cheer to someone's page. One cheer per address per page.
func Cheer(cur realm, handle string) {
	caller := callerOf(cur)
	p := mustGetPage(handle)
	if caller == p.Owner {
		panic("you cannot cheer your own page")
	}
	key := caller.String()
	if p.cheerers.Has(key) {
		panic("you already cheered @" + p.Handle)
	}
	p.cheerers.Set(key, true)
	p.Cheers++
	totalCheers++
	chain.Emit("Cheer", "handle", p.Handle, "from", key)
}

// HasCheered reports whether addr cheered the page.
func HasCheered(handle string, addr address) bool {
	p := getPage(handle)
	return p != nil && p.cheerers.Has(addr.String())
}

// Sign writes a message in a page's guestbook (140 characters max).
// The page owner can remove entries with RemoveEntry.
func Sign(cur realm, handle, message string) {
	caller := callerOf(cur)
	p := mustGetPage(handle)
	message = clean(message)
	if message == "" {
		message = defaultSignTxt
	}
	checkLen("message", message, MaxMessageLen)
	height := chainHeight()
	key := caller.String()
	if v := p.lastSign.Get(key); v != nil {
		if last := v.(int64); height-last < SignCooldown {
			panic("slow down: you signed this guestbook a moment ago")
		}
	}
	p.lastSign.Set(key, height)
	p.Guestbook = append(p.Guestbook, entry{
		Author:  caller,
		Message: message,
		Height:  height,
		Time:    time.Now(),
	})
	if len(p.Guestbook) > MaxGuestbook {
		p.Guestbook = append([]entry(nil), p.Guestbook[len(p.Guestbook)-MaxGuestbook:]...)
	}
	p.Signatures++
	totalSignatures++
	chain.Emit("Sign", "handle", p.Handle, "from", key)
}

// RemoveEntry deletes guestbook entry number n from your page, counting
// from the newest (1 is the most recent message).
func RemoveEntry(cur realm, n int) {
	p := mustOwnPage(callerOf(cur))
	if n < 1 || n > len(p.Guestbook) {
		panic("there is no guestbook entry number " + itoa(n))
	}
	i := len(p.Guestbook) - n
	gb := make([]entry, 0, len(p.Guestbook)-1)
	gb = append(gb, p.Guestbook[:i]...)
	gb = append(gb, p.Guestbook[i+1:]...)
	p.Guestbook = gb
	touch(p, "guestbook")
}

// Tip sends the GNOT attached to this call straight to the page owner.
// Attach at least 0.001 GNOT (1000ugnot). Signpost keeps nothing.
func Tip(cur realm, handle, note string) {
	caller := callerOf(cur)
	// OriginSend is what the wallet attached to the whole transaction, so
	// it is only this call's payment when a wallet called Tip directly.
	// From another realm or a MsgRun script, the coins may already have
	// been spent, so those callers are refused. These two checks go together.
	if !cur.Previous().IsUserCall() {
		panic("tips must be sent directly from a wallet")
	}
	p := mustGetPage(handle)
	if caller == p.Owner {
		panic("you cannot tip your own page")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != ugnot {
		panic("attach GNOT (ugnot) and nothing else to tip")
	}
	amount := sent[0].Amount
	if amount < MinTipUgnot {
		panic("the smallest tip is 1000ugnot (0.001 GNOT)")
	}
	note = clean(note)
	checkLen("note", note, MaxNoteLen)

	// Forward the coins before recording anything: if the send fails the
	// whole transaction reverts.
	bnk := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	bnk.SendCoins(cur.Address(), p.Owner, chain.NewCoins(chain.NewCoin(ugnot, amount)))

	p.TipTotal += amount
	p.TipCount++
	p.Tips = append(p.Tips, tip{From: caller, Amount: amount, Note: note, Time: time.Now()})
	if len(p.Tips) > MaxTipsKept {
		p.Tips = append([]tip(nil), p.Tips[len(p.Tips)-MaxTipsKept:]...)
	}
	totalTips++
	totalTipUgnot += amount
	chain.Emit("Tip", "handle", p.Handle, "from", caller.String(), "amount", itoa64(amount))
}

// ---------------------------------------------------------------- ownership

// Transfer gives your page to another address, which must not own a page.
func Transfer(cur realm, to address) {
	caller := callerOf(cur)
	p := mustOwnPage(caller)
	if !to.IsValid() {
		panic("invalid address")
	}
	if to == caller {
		panic("you already own this page")
	}
	if pageOf(to) != nil {
		panic("that address already owns a page")
	}
	if reason := checkHandleOwner(p.Handle, to); reason != "" {
		panic(reason)
	}
	owners.Remove(caller.String())
	owners.Set(to.String(), p.Handle)
	p.Owner = to
	p.Updated = time.Now()
	chain.Emit("Transfer", "handle", p.Handle, "from", caller.String(), "to", to.String())
}

// Release deletes your page and frees the handle. This cannot be undone.
func Release(cur realm, confirmHandle string) {
	caller := callerOf(cur)
	p := mustOwnPage(caller)
	if confirmHandle != p.Handle {
		panic("to delete your page, pass your handle \"" + p.Handle + "\" as confirmation")
	}
	pages.Remove(p.Handle)
	owners.Remove(caller.String())
	recent.Remove(seqKey(p.Seq))
	totalReleased++
	chain.Emit("Release", "handle", p.Handle)
}

// ---------------------------------------------------------------- moderation

// SetHidden hides a page from the home page and directory (admin only).
// A hidden page stays reachable at its own address, marked as hidden.
func SetHidden(cur realm, handle string, hidden bool) {
	if callerOf(cur) != admin {
		panic("only the Signpost admin can hide pages")
	}
	p := mustGetPage(handle)
	p.Hidden = hidden
	chain.Emit("Hidden", "handle", p.Handle, "hidden", boolStr(hidden))
}

// SetAdmin hands moderation to another address (admin only).
func SetAdmin(cur realm, next address) {
	if callerOf(cur) != admin {
		panic("only the Signpost admin can change the admin")
	}
	if !next.IsValid() {
		panic("invalid address")
	}
	admin = next
	chain.Emit("Admin", "admin", next.String())
}

// Admin returns the moderation address.
func Admin() address { return admin }

// ---------------------------------------------------------------- name service

// Profile is a read-only copy of a page, for other realms and clients.
type Profile struct {
	Handle     string
	Owner      address
	Username   string // the owner's gno.land username (r/sys/users), "" if none
	Name       string
	Bio        string
	AvatarSeed string
	Theme      string
	Links      []Link
	Cheers     int
	TipTotal   int64
	TipCount   int
	Signatures int
	Hidden     bool
	Created    time.Time
	Updated    time.Time
}

// Link is a read-only copy of a link.
type Link struct {
	Label string
	URL   string
}

// Exists reports whether handle is taken.
func Exists(handle string) bool { return pages.Has(handle) }

// HandleOf returns the handle owned by addr, or "".
func HandleOf(addr address) string {
	if p := pageOf(addr); p != nil {
		return p.Handle
	}
	return ""
}

// OwnerOf returns the address that owns handle, or "".
func OwnerOf(handle string) address {
	if p := getPage(handle); p != nil {
		return p.Owner
	}
	return ""
}

// ProfileOf returns a copy of the page for handle.
func ProfileOf(handle string) (Profile, bool) {
	p := getPage(handle)
	if p == nil {
		return Profile{}, false
	}
	links := make([]Link, len(p.Links))
	for i, l := range p.Links {
		links[i] = Link{Label: l.Label, URL: l.URL}
	}
	return Profile{
		Handle: p.Handle, Owner: p.Owner, Username: registeredName(p.Owner),
		Name: p.Name, Bio: p.Bio, AvatarSeed: p.AvatarSeed, Theme: p.Theme, Links: links,
		Cheers: p.Cheers, TipTotal: p.TipTotal, TipCount: p.TipCount,
		Signatures: p.Signatures, Hidden: p.Hidden,
		Created: p.Created, Updated: p.Updated,
	}, true
}

// AvatarOf returns the gnome for addr's page as a markdown image, or the
// gnome for the bare address when it has no page, so every address gets
// a face.
func AvatarOf(addr address, size int) string {
	if p := pageOf(addr); p != nil {
		return linkcard.Gnome(p.AvatarSeed, size, "@"+p.Handle)
	}
	return linkcard.Gnome(addr.String(), size, linkcard.ShortAddress(addr.String()))
}

// DisplayName returns "@handle" for addr when it has a page, otherwise the
// shortened address. Handy for showing people instead of g1 addresses.
func DisplayName(addr address) string {
	if h := HandleOf(addr); h != "" {
		return "@" + h
	}
	return linkcard.ShortAddress(addr.String())
}

// Count returns the number of pages.
func Count() int { return pages.Size() }

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

func chainHeight() int64 { return runtime.ChainHeight() }

// Embed returns handle's card, links and cheer/tip/sign actions as
// markdown, ready to place in another realm's Render, followed by a link
// to the full page. It returns "" for an unknown or hidden page. Every
// action link targets Signpost, wherever the card is shown.
func Embed(handle string) string {
	p := getPage(strings.ToLower(strings.TrimSpace(handle)))
	if p == nil || p.Hidden {
		return ""
	}
	return cardBlock(p, false) + "[Open @" + p.Handle + " on Signpost →](" + localPath(p.Handle) + ")\n"
}

// EmbedFor is Embed for the page owned by addr.
func EmbedFor(addr address) string {
	if p := pageOf(addr); p != nil {
		return Embed(p.Handle)
	}
	return ""
}
