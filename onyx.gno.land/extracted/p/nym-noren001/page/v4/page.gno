// Package page is the logic of a Noren home realm, shared by every page.
//
// Each person's page is a small private realm (gno.land/r/<name>/home) that
// holds one *Page and passes its verified caller in. Keeping the logic here
// means it is stored on chain once, instead of in every page: measured on
// onyx, a realm carrying this code itself locked 17,681 bytes of storage
// deposit when enabled (DECISIONS.md ADR-19).
//
// A realm calls New once and keeps the value in an unexported variable. The
// methods that change a page do not rely on that: each takes the calling
// realm's live cur (the `_ int, rlm realm` pattern), checks rlm.IsCurrent(),
// and derives the caller itself from rlm.Previous(). A page that leaks out of
// its realm, or a realm that forwards the wrong address, still cannot be
// edited by anyone but its owner. (page/v0 took a caller address instead.)
//
// page/v4 draws through noren/v3 (audit PAGE-2/5/6/7/9 fixes); noren/v2 and later escape "$" so text cannot render as
// math, and gives Card only the handle (DECISIONS.md ADR-33).
package page

import (
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/nym-noren001/noren/v3"
)

// ErrNotOwner is the panic message for an edit from anyone but the owner.
const ErrNotOwner = "only the page owner can edit this page"

// ErrCoins is the panic message for an edit sent with coins.
const ErrCoins = "editing a page takes no coins; send it again without any"

// Page is one Noren page's content: name, bio, photo, curtain, links, social
// links and layout,
// each validated by noren.CheckSlot.
type Page struct {
	owner  address
	path   string // the realm's package path, e.g. gno.land/r/nym-hana001/home
	name   string
	bio    string
	avatar string
	theme  string
	links  string // noren.EncodeLinks format
	social string // noren.EncodeSocials format
	layout string // a noren.Layouts key, or "" for the default
}

// New returns a page with its first content, checking every field. A realm
// calls it once, from init, and keeps the value.
func New(owner address, path, name, bio, avatar, theme, links, social, layout string) Page {
	if !owner.IsValid() {
		panic("page: invalid owner address")
	}
	if !strings.HasPrefix(path, "gno.land/r/") {
		panic("page: invalid realm path")
	}
	p := Page{owner: owner, path: path}
	p.publish(name, bio, avatar, theme, links, social, layout)
	return p
}

func checkField(key, value string) {
	if err := noren.CheckSlot(key, value); err != nil {
		panic(key + ": " + err.Error())
	}
}

// requireOwner refuses anyone but the owner. rlm must be the live cur of the
// realm's crossing function; the caller is the realm or wallet before it.
func (p *Page) requireOwner(_ int, rlm realm) {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	if rlm.Previous().Address() != p.owner {
		panic(ErrNotOwner)
	}
	// An edit takes no payment. Coins sent along with it would stay in the
	// page's realm with no way out, so the edit is refused instead.
	if rlm.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic(ErrCoins)
	}
}

func (p *Page) set(key, value string) {
	checkField(key, value)
	switch key {
	case noren.SlotName:
		p.name = value
	case noren.SlotBio:
		p.bio = value
	case noren.SlotAvatar:
		p.avatar = value
	case noren.SlotTheme:
		p.theme = value
	case noren.SlotLinks:
		p.links = value
	case noren.SlotSocial:
		p.social = value
	case noren.SlotLayout:
		p.layout = value
	}
}

func (p *Page) publish(name, bio, avatar, theme, links, social, layout string) {
	// Check every field first, so a bad one leaves the page unchanged.
	checkField(noren.SlotName, name)
	checkField(noren.SlotBio, bio)
	checkField(noren.SlotAvatar, avatar)
	checkField(noren.SlotTheme, theme)
	checkField(noren.SlotLinks, links)
	checkField(noren.SlotSocial, social)
	checkField(noren.SlotLayout, layout)
	p.name, p.bio, p.avatar, p.theme, p.links = name, bio, avatar, theme, links
	p.social, p.layout = social, layout
}

// Set changes one field: name, bio, avatar, theme, links, social or layout.
// Links are one per line, the label and URL separated by a tab (see
// noren.EncodeLinks for groups and archiving).
//
// The realm passes its own cur: pg.Set(0, cur, key, value).
func (p *Page) Set(_ int, rlm realm, key, value string) {
	p.requireOwner(0, rlm)
	p.set(key, formValue(key, value))
}

// formValue reads links and social links as gnoweb's edit form sends them
// (audit PAGE-10): a text box sends CRLF line endings and cannot type a tab,
// so a line may separate its fields with " | " instead. Blank lines at the end
// are dropped. Other fields are stored as sent.
func formValue(key, value string) string {
	if key != noren.SlotLinks && key != noren.SlotSocial {
		return value
	}
	value = strings.TrimRight(strings.ReplaceAll(value, "\r\n", "\n"), "\n")
	lines := strings.Split(value, "\n")
	for i, l := range lines {
		if strings.Contains(l, "\t") {
			continue
		}
		l = strings.ReplaceAll(l, " | ", "\t")
		// "Label | URL | Group" is the stored four-field form with no flags.
		if key == noren.SlotLinks && strings.Count(l, "\t") == 2 {
			l += "\t"
		}
		lines[i] = l
	}
	return strings.Join(lines, "\n")
}

// Publish replaces the whole page at once. This is what the Noren editor calls.
// The realm passes its own cur: pg.Publish(0, cur, name, bio, ...).
func (p *Page) Publish(_ int, rlm realm, name, bio, avatar, theme, links, social, layout string) {
	p.requireOwner(0, rlm)
	p.publish(name, bio, avatar, theme, links, social, layout)
}

// Owner is the only address that can edit the page.
func (p *Page) Owner() address {
	return p.owner
}

// Fields returns the stored content, for the Noren editor.
func (p *Page) Fields() (name, bio, avatar, theme, links, social, layout string) {
	return p.name, p.bio, p.avatar, p.theme, p.links, p.social, p.layout
}

func (p *Page) field(key string) string {
	switch key {
	case noren.SlotName:
		return p.name
	case noren.SlotBio:
		return p.bio
	case noren.SlotAvatar:
		return p.avatar
	case noren.SlotTheme:
		return p.theme
	case noren.SlotLinks:
		return p.links
	case noren.SlotSocial:
		return p.social
	case noren.SlotLayout:
		return p.layout
	}
	return ""
}

// Manifest lists every field with the SHA-256 of its value, one
// "<key> <hex>" per line, so the editor knows what to push after a redeploy.
func (p *Page) Manifest() string {
	var b strings.Builder
	for _, k := range noren.SlotKeys() {
		sum := sha256.Sum256([]byte(p.field(k)))
		b.WriteString(k + " " + hex.EncodeToString(sum[:]) + "\n")
	}
	return b.String()
}

func (p *Page) profile() noren.Profile {
	pr := noren.FromSlots(p.name, p.bio, p.avatar, p.theme, p.links, p.social, p.layout)
	if pr.Name == "" {
		pr.Name = "A Noren page"
	}
	pr.Avatar = SizedAvatar(pr.Avatar)
	return pr
}

// Namespace is the name or address part of the realm path: what follows /u/.
func (p *Page) Namespace() string {
	ns := strings.TrimPrefix(p.path, "gno.land/r/")
	if i := strings.Index(ns, "/"); i >= 0 {
		ns = ns[:i]
	}
	return ns
}

// Card returns a compact card of the page for other realms to show.
func (p *Page) Card() string {
	return noren.Card(p.profile(), p.Namespace())
}

// Render draws the page around blocks, the markdown the Noren hub keeps for it
// (tips, goal, wishlist, supporters, reactions, ema wall, seals).
func (p *Page) Render(blocks string) string {
	return noren.RenderPage(p.profile(), p.path, blocks)
}

// EditForm is the owner's edit form on gnoweb; it posts to the realm's Set.
func (p *Page) EditForm() string {
	var b strings.Builder
	b.WriteString("# Edit this page\n\n")
	b.WriteString("Only the owner's wallet can save changes. The Noren editor does the same with a live preview.\n\n")
	b.WriteString("<gno-form exec=\"Set\">\n")
	for _, k := range noren.SlotKeys() {
		b.WriteString("<gno-select name=\"key\" value=\"" + k + "\" />\n")
	}
	b.WriteString("<gno-textarea name=\"value\" rows=\"4\" placeholder=\"New value\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("For **links**, one per line: `Label | https://…`, or `Label | https://… | Group` to put it under a heading. ")
	b.WriteString("For **social**, one per line: `github | https://github.com/you` (x, github, youtube, instagram, tiktok, telegram, discord, bluesky, farcaster, twitch, mastodon, website). ")
	b.WriteString("Saving a field replaces the whole field.\n")
	return b.String()
}
