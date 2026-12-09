// Package home is a Noren page (暖簾): one person's page on gno.land, shown at
// gno.land/u/<name>. It holds the page's own content (name, bio, photo,
// curtain and links) and shows the blocks the Noren hub keeps for it: tips,
// goal, wishlist, supporters, reactions and the ema wall of wishes.
//
// Only the owner can change the content. The realm is private, so the Noren
// editor can redeploy a newer template at the same path and push the content
// back; Manifest tells it what to push.
//
// This file is the template the Noren app fills in for each owner: it
// replaces the module path and the owner address below.
package home

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/nym-noren001/noren/v0"

	"gno.land/r/nym-noren001/hub/v1"
)

// homePath is this realm's package path. The template generator replaces it.
const homePath = "gno.land/r/nym-norenfan001/home"

// owner is the only address that can edit this page. The template generator
// writes it into the source, so ownership never depends on who called init.
var owner = address("g15xvy5ahp06k54q3acne7z4vlsee9h6ec2yf8ey") // noren:owner

// The page content, each field already validated by noren.CheckSlot.
var (
	name   string
	bio    string
	avatar string
	theme  string
	links  string // noren.EncodeLinks format
)

// init writes the page's first content. The Noren app generates this block
// from the editor, so a page is complete the moment it is deployed.
func init() {
	// noren:content-begin
	setField(noren.SlotName, "Fan Test 暖簾")
	setField(noren.SlotBio, "Testing Noren end to end on onyx.")
	setField(noren.SlotAvatar, "https://avatars.githubusercontent.com/u/1?v=4")
	setField(noren.SlotTheme, "matcha")
	setField(noren.SlotLinks, "My zine 暖簾\thttps://example.com/zine\nShop\thttps://shop.example.com\nyoutube.com\thttps://youtube.com/@noren")
	// noren:content-end
}

// callerOf returns who called the crossing function rlm belongs to, after
// checking that rlm is that function's live realm.
func callerOf(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	return rlm.Previous().Address()
}

func requireOwner(_ int, rlm realm) {
	if callerOf(0, rlm) != owner {
		panic("only the page owner can edit this page")
	}
}

func checkField(key, value string) {
	if err := noren.CheckSlot(key, value); err != nil {
		panic(key + ": " + err.Error())
	}
}

func setField(key, value string) {
	checkField(key, value)
	switch key {
	case noren.SlotName:
		name = value
	case noren.SlotBio:
		bio = value
	case noren.SlotAvatar:
		avatar = value
	case noren.SlotTheme:
		theme = value
	case noren.SlotLinks:
		links = value
	}
}

// Set changes one field of the page: name, bio, avatar, theme or links.
// Links are one per line, the label and URL separated by a tab.
func Set(cur realm, key, value string) {
	requireOwner(0, cur)
	setField(key, value)
}

// Publish replaces the whole page in one transaction. This is what the Noren
// editor calls.
func Publish(cur realm, newName, newBio, newAvatar, newTheme, newLinks string) {
	requireOwner(0, cur)
	// Check every field first, so a bad one leaves the page unchanged.
	checkField(noren.SlotName, newName)
	checkField(noren.SlotBio, newBio)
	checkField(noren.SlotAvatar, newAvatar)
	checkField(noren.SlotTheme, newTheme)
	checkField(noren.SlotLinks, newLinks)
	setField(noren.SlotName, newName)
	setField(noren.SlotBio, newBio)
	setField(noren.SlotAvatar, newAvatar)
	setField(noren.SlotTheme, newTheme)
	setField(noren.SlotLinks, newLinks)
}

func field(key string) string {
	switch key {
	case noren.SlotName:
		return name
	case noren.SlotBio:
		return bio
	case noren.SlotAvatar:
		return avatar
	case noren.SlotTheme:
		return theme
	case noren.SlotLinks:
		return links
	}
	return ""
}

// Manifest lists every field with the SHA-256 of its value, one
// "<key> <hex>" per line, so the editor knows what to push after a redeploy.
func Manifest() string {
	var b strings.Builder
	for _, k := range noren.SlotKeys() {
		sum := sha256.Sum256([]byte(field(k)))
		b.WriteString(k + " " + hex.EncodeToString(sum[:]) + "\n")
	}
	return b.String()
}

// Fields returns the page's stored content, for the Noren editor.
func Fields() (fieldName, fieldBio, fieldAvatar, fieldTheme, fieldLinks string) {
	return name, bio, avatar, theme, links
}

// Owner returns the page owner's address.
func Owner() string {
	return owner.String()
}

func profile() noren.Profile {
	p := noren.FromSlots(name, bio, avatar, theme, links)
	if p.Name == "" {
		p.Name = "A Noren page"
	}
	p.Avatar = sizedAvatar(p.Avatar)
	return p
}

// avatarPixels is the size a photo is asked for. gnoweb shows an image at its
// own size and markdown cannot set one, so the photo is fetched small instead.
const avatarPixels = "128"

// sizedAvatar asks the photo's host for a small version: GitHub avatars take
// an s=<pixels> parameter, imgur serves a 160-pixel thumbnail when "t" follows
// the image id. Other sources (ipfs://, SVG data URIs) are shown as they are;
// Noren's uploader sizes them before pinning. The stored value is unchanged.
func sizedAvatar(a string) string {
	const gh = "https://avatars.githubusercontent.com/"
	const imgur = "https://i.imgur.com/"
	switch {
	case strings.HasPrefix(a, gh):
		base, query := a, ""
		if i := strings.Index(a, "?"); i >= 0 {
			base, query = a[:i], a[i+1:]
		}
		kept := []string{}
		for _, kv := range strings.Split(query, "&") {
			if kv != "" && !strings.HasPrefix(kv, "s=") && !strings.HasPrefix(kv, "size=") {
				kept = append(kept, kv)
			}
		}
		kept = append(kept, "s="+avatarPixels)
		return base + "?" + strings.Join(kept, "&")
	case strings.HasPrefix(a, imgur):
		file := a[len(imgur):]
		dot := strings.LastIndex(file, ".")
		if dot < 5 || dot > 8 || strings.ContainsAny(file, "/?#") || !isAlnum(file[:dot]) {
			return a
		}
		return imgur + file[:dot] + "t" + file[dot:]
	}
	return a
}

func isAlnum(s string) bool {
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9') {
			return false
		}
	}
	return true
}

// Card returns a compact card of this page for other realms to show.
func Card() string {
	return noren.Card(profile(), "/u/"+homeNamespace())
}

// homeNamespace is the name or address part of homePath.
func homeNamespace() string {
	ns := strings.TrimPrefix(homePath, "gno.land/r/")
	if i := strings.Index(ns, "/"); i >= 0 {
		ns = ns[:i]
	}
	return ns
}

// Render shows the page. "edit" shows the owner's edit forms, which post
// straight to this realm.
func Render(path string) string {
	if path == "edit" {
		return renderEdit()
	}
	blocks := hub.PageBlocks(owner.String())
	if seals := hub.SealsOf(owner.String()); seals != "" {
		blocks += "\n" + seals
	}
	return noren.RenderPage(profile(), homePath, blocks)
}

func renderEdit() string {
	var b strings.Builder
	b.WriteString("# Edit this page\n\n")
	b.WriteString("Only the owner's wallet can save changes. The Noren editor does the same with a live preview.\n\n")
	b.WriteString("<gno-form exec=\"Set\">\n")
	for _, k := range noren.SlotKeys() {
		b.WriteString("<gno-select name=\"key\" value=\"" + k + "\" />\n")
	}
	b.WriteString("<gno-textarea name=\"value\" rows=\"4\" placeholder=\"New value\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}
