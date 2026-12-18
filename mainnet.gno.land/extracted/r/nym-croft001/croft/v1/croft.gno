package croft

import (
	"chain/runtime"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/feed/v1"
	"gno.land/r/nym-croft001/tipjar/v1"
	"gno.land/r/nym-croft001/poll/v1"
	"gno.land/r/nym-croft001/rsvp/v1"
	susers "gno.land/r/sys/users"
)

// Claim creates the caller's primary Croft page.
// An empty handle assigns an address alias (first 10 chars of the address).
// A non-empty handle requires that the caller owns that registered namespace
// in r/sys/users (or matches the caller's own address).
func Claim(cur realm, handle string) {
	caller := requireUserCaller(cur)
	h := strings.TrimSpace(handle)
	if h == "" {
		if byOwner.Has(caller.String()) {
			panic("caller already owns a Croft page")
		}
		h = makeAddressAlias(caller)
	} else {
		if len(ownerPages(caller)) >= MaxPagesPerOwner {
			panic("owner already has max pages (" + strconv.Itoa(MaxPagesPerOwner) + ")")
		}
		if err := validateHandleChars(h); err != nil {
			panic("invalid handle: " + err.Error())
		}
		if !ownsNamespace(caller, h) {
			panic("handle requires ownership of the registered namespace")
		}
		if pages.Has(h) {
			panic("handle is already claimed")
		}
	}

	requireSinglePortfolio(caller, croftkit.DefaultPageType, h)
	createPage(caller, h, true)
	recordAction(caller, "Claim")
}

// CreatePage creates an additional sub-page "<primaryHandle>/<subSlug>" owned
// by the caller (up to MaxPagesPerOwner pages total). Caller must first hold
// a primary page via Claim or ApplyCroftfile.
func CreatePage(cur realm, subSlug string) string {
	caller := requireUserCaller(cur)
	primary := PageOf(caller.String())
	if primary == "" {
		panic("caller must claim a primary page before creating sub-pages")
	}
	if len(ownerPages(caller)) >= MaxPagesPerOwner {
		panic("owner already has max pages (" + strconv.Itoa(MaxPagesPerOwner) + ")")
	}

	sub := strings.TrimSpace(subSlug)
	if err := validateHandleChars(sub); err != nil {
		panic("invalid sub-page slug: " + err.Error())
	}
	root := rootHandleOf(caller)
	// R-02: Verify caller actually owns the root page before minting sub-pages under it.
	rootPage := getPage(root)
	if rootPage == nil || rootPage.Owner != caller {
		panic("caller must own root page '" + root + "' to create sub-pages under it")
	}
	if data, isCurrent := susers.ResolveName(root); data != nil && isCurrent && data.Addr().IsValid() && data.Addr() != caller {
		panic("caller does not own namespace '" + root + "'")
	}
	full := root + "/" + sub
	if err := croftkit.ValidatePageID(full); err != nil {
		panic("invalid sub-page handle: " + err.Error())
	}
	if pages.Has(full) {
		panic("page slug already exists: " + full)
	}

	p := createPage(caller, full, false)
	p.Type = croftkit.PageTypeProject
	recordAction(caller, "CreatePage")
	return full
}

// ApplyCroftfile parses, validates, and applies a Croftfile to the caller's primary page.
// If the caller does not yet have a page, one is implicitly claimed with an address alias.
func ApplyCroftfile(cur realm, src string) {
	caller := requireUserCaller(cur)
	spec, errs := validateSpec(src)
	if len(errs) > 0 {
		panic("invalid croftfile:\n" + strings.Join(errs, "\n"))
	}

	if strings.TrimSpace(spec.Title) == "" {
		panic("title is required in Croftfile")
	}
	page := getOrCreatePage(caller)
	requireSinglePortfolio(page.Owner, spec.Type, page.Handle)
	applySpecToPage(cur, page, spec)
	recordAction(caller, "ApplyCroftfile")
}

// PublishCroftfile creates or updates a named Croft page from a complete
// Croftfile in a single transaction. Used by Croft Studio and gnomcp AI agents.
// - If slug already matches an existing page owned/editable by caller, updates it.
// - Otherwise creates <slug> (if owned Gno namespace) or <rootHandle>/<slug>.
func PublishCroftfile(cur realm, slug, src string) string {
	caller := requireUserCaller(cur)
	spec, errs := validateSpec(src)
	if len(errs) > 0 {
		panic("invalid croftfile:\n" + strings.Join(errs, "\n"))
	}
	if strings.TrimSpace(spec.Title) == "" {
		panic("title is required in Croftfile")
	}

	cleanSlug := strings.TrimSpace(slug)
	if cleanSlug == "" {
		// Portfolio pages default to the creator's username (or short address alias).
		if spec.Type == "" || spec.Type == croftkit.PageTypePortfolio {
			cleanSlug = rootHandleOf(caller)
		} else {
			panic("slug is required — enter a short URL slug like 'the-commit' or 'demo-day'")
		}
	}

	var targetHandle string
	if strings.Contains(cleanSlug, "/") {
		targetHandle = cleanSlug
	} else {
		if err := validateHandleChars(cleanSlug); err != nil {
			panic("invalid slug: " + err.Error())
		}
		targetHandle = cleanSlug
	}

	page := getPage(targetHandle)
	if page != nil {
		if page.Owner != caller && !page.Editors.Has(caller.String()) {
			panic("slug '" + targetHandle + "' is already owned by another creator")
		}
		requireNoFundingChangeByEditor(caller, page, spec.Slots)
	} else {
		if strings.Contains(cleanSlug, "/") {
			panic("page not found: " + cleanSlug + " (use a flat slug without '/' to create a new page)")
		}
		requireSlugNotSquatted(caller, targetHandle)
		if len(ownerPages(caller)) >= MaxPagesPerOwner {
			panic("owner already has max pages (" + strconv.Itoa(MaxPagesPerOwner) + ")")
		}
		setPrimary := !byOwner.Has(caller.String())
		page = createPage(caller, targetHandle, setPrimary)
	}

	requireSinglePortfolio(page.Owner, spec.Type, page.Handle)
	applySpecToPage(cur, page, spec)
	recordAction(caller, "PublishCroftfile")
	return page.Handle
}

// ApplyCroftfileFor applies a Croftfile to a specific page (owner or editor).
func ApplyCroftfileFor(cur realm, handle, src string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	spec, errs := validateSpec(src)
	if len(errs) > 0 {
		panic("invalid croftfile:\n" + strings.Join(errs, "\n"))
	}
	if strings.TrimSpace(spec.Title) == "" {
		panic("title is required in Croftfile")
	}
	requireNoFundingChangeByEditor(caller, page, spec.Slots)
	requireSinglePortfolio(page.Owner, spec.Type, page.Handle)
	applySpecToPage(cur, page, spec)
	recordAction(caller, "ApplyCroftfileFor")
}

func applySpecToPage(cur realm, page *Page, spec croftkit.Spec) {
	page.Title = spec.Title
	page.Type = spec.Type
	page.Tags = spec.Tags
	page.Theme = spec.Theme
	page.Icon = spec.Icon
	page.AvatarURL = spec.Avatar
	page.CoverURL = spec.Cover
	page.ButtonStyle = spec.ButtonStyle
	page.Accent = spec.Accent
	page.LinkColor = spec.LinkColor
	page.CardStyle = spec.CardStyle
	page.WidgetEmojis = spec.WidgetEmojis
	page.Slots = spec.Slots
	touchPage(page)
	syncPageHostHooks(cur, page)
}

// SetProfile sets or updates the caller's optional display name and avatar PFP.
// Works for any wallet without requiring a portfolio or any Croft page.
// avatar accepts built-in presets ("man-1".."man-5", "woman-1".."woman-5", "default"),
// a custom https:// image URL, or "" to keep/clear.
// SetUsername sets or updates the caller's Croft username/display name
// without creating any portfolio or other page.
func SetUsername(cur realm, username string) {
	caller := requireUserCaller(cur)
	name := strings.TrimSpace(username)
	if name == "" {
		panic("username is required — please enter your preferred username")
	}
	if err := croftkit.CheckPrintableSingleLine(name); err != nil {
		panic("invalid username: " + err.Error())
	}
	if utf8.RuneCountInString(name) > croftkit.MaxDisplayChars {
		panic("username exceeds max length of " + strconv.Itoa(croftkit.MaxDisplayChars) + " characters")
	}
	prof := claimDisplayName(caller, name)
	prof.Updated = runtime.ChainHeight()
	profiles.Set(caller.String(), prof)
	recordAction(caller, "SetUsername")
}

// SetAvatar sets or updates the caller's avatar PFP ("mike".."zara", "default",
// or https:// image URL) without requiring a display name or creating any page.
func SetAvatar(cur realm, avatar string) {
	caller := requireUserCaller(cur)
	raw := strings.TrimSpace(avatar)
	if raw == "" {
		panic("avatar is required — choose a built-in preset (e.g. mike, jenny, default) or https:// URL")
	}
	avURL, err := croftkit.ResolveAvatarURL(raw)
	if err != nil {
		panic(err.Error())
	}
	prof := getProfile(caller)
	if prof == nil {
		prof = &Profile{}
	}
	prof.AvatarURL = avURL
	prof.Updated = runtime.ChainHeight()
	profiles.Set(caller.String(), prof)
	recordAction(caller, "SetAvatar")
}

func SetProfile(cur realm, displayName, avatar string) {
	caller := requireUserCaller(cur)
	prof := getProfile(caller)
	name := strings.TrimSpace(displayName)
	if name == "" && (prof == nil || prof.DisplayName == "") {
		panic("display name is required — please enter your preferred display name")
	}
	if err := croftkit.CheckPrintableSingleLine(name); err != nil {
		panic("invalid display name: " + err.Error())
	}
	if utf8.RuneCountInString(name) > croftkit.MaxDisplayChars {
		panic("display name exceeds max length of " + strconv.Itoa(croftkit.MaxDisplayChars) + " characters")
	}
	avURL, err := croftkit.ResolveAvatarURL(avatar)
	if err != nil {
		panic(err.Error())
	}
	if name != "" {
		prof = claimDisplayName(caller, name)
	} else if prof == nil {
		prof = &Profile{}
	}
	if strings.TrimSpace(avatar) != "" {
		prof.AvatarURL = avURL
	}
	prof.Updated = runtime.ChainHeight()
	profiles.Set(caller.String(), prof)
	recordAction(caller, "SetProfile")
}

// QuickCreatePage creates any Croft page type (community, event, project,
// project:technical, project:creative, project:research, campaign, portfolio)
// in one transaction with optional avatar (preset or https://) and cover image URL.
// Does NOT require claiming a portfolio or primary page first, and never
// overwrites an existing page.
func QuickCreatePage(cur realm, pageType, slug, title, avatar, coverImgURL string) string {
	caller := requireUserCaller(cur)
	if len(ownerPages(caller)) >= MaxPagesPerOwner {
		panic("owner already has max pages (" + strconv.Itoa(MaxPagesPerOwner) + ")")
	}

	rawType := strings.ToLower(strings.TrimSpace(pageType))
	if rawType == "" {
		panic("pageType is required (community, event, project, campaign, portfolio)")
	}
	var tplSrc string
	switch rawType {
	case "project:technical":
		tplSrc = croftkit.ProjectStarterTemplate("technical")
	case "project:creative":
		tplSrc = croftkit.ProjectStarterTemplate("creative")
	case "project:research":
		tplSrc = croftkit.ProjectStarterTemplate("research")
	case "project:swarm":
		tplSrc = croftkit.ProjectStarterTemplate("swarm")
	default:
		pt := croftkit.NormalizePageType(rawType)
		if !croftkit.IsValidPageType(pt) {
			panic("unknown page type: " + rawType + " (allowed: community, event, project, campaign, portfolio)")
		}
		tplSrc = croftkit.StarterTemplate(pt)
	}

	spec, errs := validateSpec(tplSrc)
	if len(errs) > 0 {
		panic("invalid starter template: " + strings.Join(errs, "; "))
	}

	t := strings.TrimSpace(title)
	if t == "" {
		panic("title is required — enter your page title")
	}
	if err := croftkit.CheckPrintableSingleLine(t); err != nil {
		panic("invalid title: " + err.Error())
	}
	if utf8.RuneCountInString(t) > croftkit.MaxTitleChars {
		panic("title exceeds max length of " + strconv.Itoa(croftkit.MaxTitleChars) + " characters")
	}
	spec.Title = t

	avURL, err := croftkit.ResolveAvatarURL(avatar)
	if err != nil {
		panic(err.Error())
	}
	cvURL, err := croftkit.ValidateCoverURL(coverImgURL)
	if err != nil {
		panic(err.Error())
	}

	// Flat top-level slug (v0:<slug>); portfolio pages default to creator's username.
	cleanSlug := strings.TrimSpace(slug)
	if cleanSlug == "" {
		if spec.Type == "" || spec.Type == croftkit.PageTypePortfolio {
			cleanSlug = rootHandleOf(caller)
		} else {
			panic("slug is required — enter a short URL slug like 'the-commit' or 'demo-day'")
		}
	}
	if err := validateHandleChars(cleanSlug); err != nil {
		panic("invalid slug: " + err.Error())
	}
	setPrimary := !byOwner.Has(caller.String())
	handle := cleanSlug
	if handle == "" || pages.Has(handle) {
		panic("page handle already exists: " + handle)
	}
	requireSlugNotSquatted(caller, handle)

	requireSinglePortfolio(caller, spec.Type, handle)
	page := createPage(caller, handle, setPrimary)
	applySpecToPage(cur, page, spec)
	if avURL != "" {
		page.AvatarURL = avURL
		// Also populate owner's profile avatar if unset so PFP shows across Croft.
		prof := getProfile(caller)
		if prof == nil {
			profiles.Set(caller.String(), &Profile{
				AvatarURL: avURL,
				Updated:   runtime.ChainHeight(),
			})
		} else if prof.AvatarURL == "" {
			prof.AvatarURL = avURL
			prof.Updated = runtime.ChainHeight()
		}
	}
	if cvURL != "" {
		page.CoverURL = cvURL
	}
	recordAction(caller, "QuickCreatePage")
	return handle
}

// SetPageImagesFor sets or updates the avatar (preset or https:// URL) and cover
// image (https:// URL) for a specific page (owner or editor).
func SetPageImagesFor(cur realm, handle, avatar, coverImgURL string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	if strings.TrimSpace(avatar) != "" {
		avURL, err := croftkit.ResolveAvatarURL(avatar)
		if err != nil {
			panic(err.Error())
		}
		page.AvatarURL = avURL
	}
	if strings.TrimSpace(coverImgURL) != "" {
		cvURL, err := croftkit.ValidateCoverURL(coverImgURL)
		if err != nil {
			panic(err.Error())
		}
		page.CoverURL = cvURL
	}
	touchPage(page)
	recordAction(caller, "SetPageImagesFor")
}

// SetStyleFor updates the button style (filled | outline) and card density
// (cards | compact) for a specific page (owner or editor).
func SetStyleFor(cur realm, handle, buttonStyle, cardStyle string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	bs := strings.ToLower(strings.TrimSpace(buttonStyle))
	cs := strings.ToLower(strings.TrimSpace(cardStyle))
	if bs != "" {
		if !croftkit.IsValidButtonStyle(bs) {
			panic("unknown button style: " + bs + " (allowed: filled, outline)")
		}
		page.ButtonStyle = bs
	}
	if cs != "" {
		if !croftkit.IsValidCardStyle(cs) {
			panic("unknown card style: " + cs + " (allowed: cards, compact)")
		}
		page.CardStyle = cs
	}
	touchPage(page)
	recordAction(caller, "SetStyleFor")
}

// SetTypeFor updates the page type (portfolio | project | event | community | campaign)
// for a specific page (owner or editor).
func SetTypeFor(cur realm, handle, pageType string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	t := croftkit.NormalizePageType(pageType)
	if !croftkit.IsValidPageType(t) {
		panic("unknown page type: " + t)
	}
	requireSinglePortfolio(page.Owner, t, page.Handle)
	page.Type = t
	if page.Type == croftkit.PageTypeCommunity {
		feed.EnableCommunityFromHost(cross(cur), page.Owner, page.Handle)
	}
	touchPage(page)
	recordAction(caller, "SetTypeFor")
}

// SetTagsFor updates the comma-separated discovery tags for a specific page (owner or editor).
func SetTagsFor(cur realm, handle, tagsCSV string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	tags, err := croftkit.ParseTags(tagsCSV)
	if err != nil {
		panic("invalid tags: " + err.Error())
	}
	page.Tags = tags
	touchPage(page)
	recordAction(caller, "SetTagsFor")
}

// SetTitle updates the title of the caller's primary page.
func SetTitle(cur realm, title string) {
	caller := requireUserCaller(cur)
	page := requireOwnedPage(caller)
	setTitleOnPage(page, title)
	recordAction(caller, "SetTitle")
}

// SetTitleFor updates the title of a specific page (owner or editor).
func SetTitleFor(cur realm, handle, title string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	setTitleOnPage(page, title)
	recordAction(caller, "SetTitleFor")
}

func setTitleOnPage(page *Page, title string) {
	t := strings.TrimSpace(title)
	if t == "" {
		panic("title cannot be empty")
	}
	if err := croftkit.CheckPrintableSingleLine(t); err != nil {
		panic("invalid title: " + err.Error())
	}
	if utf8.RuneCountInString(t) > croftkit.MaxTitleChars {
		panic("title exceeds max length of " + strconv.Itoa(croftkit.MaxTitleChars) + " characters")
	}
	page.Title = t
	touchPage(page)
}

// SetTheme updates the theme of the caller's primary page (ember | oak | moss).
func SetTheme(cur realm, theme string) {
	caller := requireUserCaller(cur)
	page := requireOwnedPage(caller)
	setThemeOnPage(page, theme)
	recordAction(caller, "SetTheme")
}

// SetThemeFor updates the theme of a specific page (owner or editor).
func SetThemeFor(cur realm, handle, theme string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	setThemeOnPage(page, theme)
	recordAction(caller, "SetThemeFor")
}

func setThemeOnPage(page *Page, theme string) {
	t := strings.TrimSpace(theme)
	if !croftkit.IsValidTheme(t) {
		panic("unknown theme: " + t)
	}
	page.Theme = t
	touchPage(page)
}

// AddSlot appends a validated widget slot to the caller's primary page.
func AddSlot(cur realm, kind, cfg string) {
	caller := requireUserCaller(cur)
	page := requireOwnedPage(caller)
	addSlotToPage(cur, page, kind, cfg)
	recordAction(caller, "AddSlot")
}

// AddSlotFor appends a validated widget slot to a specific page (owner or editor).
func AddSlotFor(cur realm, handle, kind, cfg string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	k := strings.TrimSpace(kind)
	if caller != page.Owner && (k == "tipjar" || k == "donate") {
		panic("unauthorized: only the page owner may modify tipjar or donate funding configuration")
	}
	addSlotToPage(cur, page, kind, cfg)
	recordAction(caller, "AddSlotFor")
}

func addSlotToPage(cur realm, page *Page, kind, cfg string) {
	if len(page.Slots) >= croftkit.MaxSlots {
		panic("page already has max slots (" + strconv.Itoa(croftkit.MaxSlots) + ")")
	}
	k := strings.TrimSpace(kind)
	c := strings.TrimSpace(cfg)
	if len(c) > croftkit.MaxSlotCfgBytes {
		panic("widget config exceeds max size")
	}
	entry := getActiveKind(k)
	if entry == nil {
		panic("widget kind not found or disabled: " + k)
	}
	if err := safeValidateCfg(entry.W, c); err != nil {
		panic("invalid widget config: " + err.Error())
	}
	page.Slots = append(page.Slots, croftkit.Slot{Kind: k, Cfg: c})
	touchPage(page)
	if k == "tipjar" || k == "donate" {
		tipjar.SyncGoalCapFromHost(cross(cur), page.Owner, page.Handle, c)
	}
}

// CreateBlankPage creates a clean, empty Croft page of any type (community,
// event, project, campaign, portfolio) with no prefilled template slots so the
// owner can add and customize widgets from scratch. Enforces slug & title.
func CreateBlankPage(cur realm, pageType, slug, title, avatar, coverImgURL string) string {
	caller := requireUserCaller(cur)
	if len(ownerPages(caller)) >= MaxPagesPerOwner {
		panic("owner already has max pages (" + strconv.Itoa(MaxPagesPerOwner) + ")")
	}
	rawType := strings.ToLower(strings.TrimSpace(pageType))
	if rawType == "" {
		panic("pageType is required (community, event, project, campaign, portfolio)")
	}
	pt := croftkit.NormalizePageType(rawType)
	if !croftkit.IsValidPageType(pt) {
		panic("unknown page type: " + rawType + " (allowed: community, event, project, campaign, portfolio)")
	}
	t := strings.TrimSpace(title)
	if t == "" {
		panic("title is required — enter your page title")
	}
	if err := croftkit.CheckPrintableSingleLine(t); err != nil {
		panic("invalid title: " + err.Error())
	}
	if utf8.RuneCountInString(t) > croftkit.MaxTitleChars {
		panic("title exceeds max length of " + strconv.Itoa(croftkit.MaxTitleChars) + " characters")
	}
	cleanSlug := strings.TrimSpace(slug)
	if cleanSlug == "" {
		panic("slug is required — enter a short URL slug like 'my-guild' or 'my-project'")
	}
	if err := validateHandleChars(cleanSlug); err != nil {
		panic("invalid slug: " + err.Error())
	}
	avURL, err := croftkit.ResolveAvatarURL(avatar)
	if err != nil {
		panic(err.Error())
	}
	cvURL, err := croftkit.ValidateCoverURL(coverImgURL)
	if err != nil {
		panic(err.Error())
	}
	setPrimary := !byOwner.Has(caller.String())
	handle := cleanSlug
	if pages.Has(handle) {
		panic("page handle already exists: " + handle)
	}
	requireSlugNotSquatted(caller, handle)
	requireSinglePortfolio(caller, pt, handle)
	page := createPage(caller, handle, setPrimary)
	page.Type = pt
	page.Title = t
	page.AvatarURL = avURL
	page.CoverURL = cvURL
	if pt == croftkit.PageTypeCommunity {
		feed.EnableCommunityFromHost(cross(cur), page.Owner, page.Handle)
	}
	recordAction(caller, "CreateBlankPage")
	return handle
}

// EditSlotFor replaces the config string of an existing widget slot in place (owner or editor).
func EditSlotFor(cur realm, handle string, index int, cfg string) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	if index < 0 || index >= len(page.Slots) {
		panic("slot index out of range")
	}
	c := strings.TrimSpace(cfg)
	if len(c) > croftkit.MaxSlotCfgBytes {
		panic("widget config exceeds max size")
	}
	k := page.Slots[index].Kind
	if caller != page.Owner && (k == "tipjar" || k == "donate") {
		panic("unauthorized: only the page owner may modify tipjar or donate funding configuration")
	}
	entry := getActiveKind(k)
	if entry == nil {
		panic("widget kind not found or disabled: " + k)
	}
	if err := safeValidateCfg(entry.W, c); err != nil {
		panic("invalid widget config: " + err.Error())
	}
	page.Slots[index].Cfg = c
	touchPage(page)
	if k == "tipjar" || k == "donate" {
		tipjar.SyncGoalCapFromHost(cross(cur), page.Owner, page.Handle, c)
	}
	recordAction(caller, "EditSlotFor")
}

// RemoveSlot removes the slot at index from the caller's primary page.
func RemoveSlot(cur realm, index int) {
	caller := requireUserCaller(cur)
	page := requireOwnedPage(caller)
	removeSlotFromPage(cur, page, index)
	recordAction(caller, "RemoveSlot")
}

// RemoveSlotFor removes the slot at index from a specific page (owner or editor).
func RemoveSlotFor(cur realm, handle string, index int) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	if index >= 0 && index < len(page.Slots) {
		k := page.Slots[index].Kind
		if caller != page.Owner && (k == "tipjar" || k == "donate") {
			panic("unauthorized: only the page owner may modify tipjar or donate funding configuration")
		}
	}
	removeSlotFromPage(cur, page, index)
	recordAction(caller, "RemoveSlotFor")
}

func removeSlotFromPage(cur realm, page *Page, index int) {
	if index < 0 || index >= len(page.Slots) {
		panic("slot index out of range")
	}
	removedKind := page.Slots[index].Kind
	page.Slots = append(page.Slots[:index], page.Slots[index+1:]...)
	touchPage(page)
	// M-04: Clear tipjar goal/beneficiary when the last tipjar/donate slot is removed.
	if removedKind == "tipjar" || removedKind == "donate" {
		hasTipjar := false
		for _, s := range page.Slots {
			if s.Kind == "tipjar" || s.Kind == "donate" {
				hasTipjar = true
				break
			}
		}
		if !hasTipjar {
			tipjar.SyncGoalCapFromHost(cross(cur), page.Owner, page.Handle, "")
		}
	}
}

// MoveSlot moves the slot at index up (dir < 0) or down (dir > 0) on the caller's primary page.
func MoveSlot(cur realm, index, dir int) {
	caller := requireUserCaller(cur)
	page := requireOwnedPage(caller)
	moveSlotOnPage(page, index, dir)
	recordAction(caller, "MoveSlot")
}

// MoveSlotFor moves a slot on a specific page (owner or editor).
func MoveSlotFor(cur realm, handle string, index, dir int) {
	caller := requireUserCaller(cur)
	page := requireEditablePage(caller, handle)
	moveSlotOnPage(page, index, dir)
	recordAction(caller, "MoveSlotFor")
}

func moveSlotOnPage(page *Page, index, dir int) {
	if index < 0 || index >= len(page.Slots) {
		panic("slot index out of range")
	}
	target := index
	if dir < 0 {
		target = index - 1
	} else if dir > 0 {
		target = index + 1
	} else {
		return
	}
	if target < 0 || target >= len(page.Slots) {
		panic("cannot move slot out of bounds")
	}
	page.Slots[index], page.Slots[target] = page.Slots[target], page.Slots[index]
	touchPage(page)
}

// SetHidden unpublishes (hidden=true) or republishes (hidden=false) the caller's primary page.
func SetHidden(cur realm, hidden bool) {
	caller := requireUserCaller(cur)
	page := requireOwnedPage(caller)
	page.Hidden = hidden
	touchPage(page)
	recordAction(caller, "SetHidden")
}

// SetHiddenFor unpublishes or republishes a specific page. Strictly owner-only (editors rejected, T13).
func SetHiddenFor(cur realm, handle string, hidden bool) {
	caller := requireUserCaller(cur)
	page := requireOwnedPageByHandle(caller, handle)
	page.Hidden = hidden
	touchPage(page)
	recordAction(caller, "SetHiddenFor")
}

// --- Editors / co-owners (owner-only, T13) ---

// AddCommunityMember grants posting rights on the caller's community page feed
// by g1... address, r/sys/users username (with or without leading '@'), or Croft username.
func AddCommunityMember(cur realm, handle, memberOrUsername string) {
	caller := requireUserCaller(cur)
	page := requireOwnedPageByHandle(caller, handle)
	memberAddr := resolveMemberAddress(memberOrUsername)
	feed.AddMemberFromHost(cross(cur), page.Owner, page.Handle, memberAddr)
	recordAction(caller, "AddCommunityMember")
}

// RemoveCommunityMember revokes posting rights on the caller's community page feed
// by g1... address, r/sys/users username (with or without leading '@'), or Croft username.
func RemoveCommunityMember(cur realm, handle, memberOrUsername string) {
	caller := requireUserCaller(cur)
	page := requireOwnedPageByHandle(caller, handle)
	memberAddr := resolveMemberAddress(memberOrUsername)
	feed.RemoveMemberFromHost(cross(cur), page.Owner, page.Handle, memberAddr)
	recordAction(caller, "RemoveCommunityMember")
}

func resolveMemberAddress(raw string) address {
	s := strings.TrimSpace(raw)
	if s == "" {
		panic("member address or username is required")
	}
	if addr := address(s); addr.IsValid() {
		return addr
	}
	name := strings.TrimPrefix(s, "@")
	lower := strings.ToLower(name)
	if data, isCurrent := susers.ResolveName(name); data != nil && isCurrent && data.Addr().IsValid() {
		return data.Addr()
	}
	if lower != name {
		if data, isCurrent := susers.ResolveName(lower); data != nil && isCurrent && data.Addr().IsValid() {
			return data.Addr()
		}
	}
	if rawAddr := usernames.Get(lower); rawAddr != nil {
		if matched := address(rawAddr.(string)); matched.IsValid() {
			return matched
		}
	}
	panic("could not resolve '" + s + "' as a g1... address, r/sys/users name, or Croft username")
}

// AddEditor grants editor permissions on handle to editor. Editors can edit
// title, theme, slots, and Croftfile, but cannot hide, manage editors, or transfer ownership.
func AddEditor(cur realm, handle string, editor address) {
	caller := requireUserCaller(cur)
	page := requireOwnedPageByHandle(caller, handle)
	if !editor.IsValid() {
		panic("invalid editor address")
	}
	if editor == page.Owner {
		panic("owner already has full control")
	}
	if page.Editors.Has(editor.String()) {
		return
	}
	if page.Editors.Size() >= MaxEditorsPerPage {
		panic("page already has max editors (" + strconv.Itoa(MaxEditorsPerPage) + ")")
	}
	page.Editors.Set(editor.String(), true)
	touchPage(page)
	recordAction(caller, "AddEditor")
}

// RemoveEditor revokes editor permissions on handle from editor (owner-only).
func RemoveEditor(cur realm, handle string, editor address) {
	caller := requireUserCaller(cur)
	page := requireOwnedPageByHandle(caller, handle)
	page.Editors.Remove(editor.String())
	touchPage(page)
	recordAction(caller, "RemoveEditor")
}

// --- Two-step ownership transfer ---

// OfferTransfer initiates (or cancels when newOwner == "") a two-step ownership
// transfer for handle. Strictly owner-only.
func OfferTransfer(cur realm, handle string, newOwner address) {
	caller := requireUserCaller(cur)
	page := requireOwnedPageByHandle(caller, handle)
	if newOwner == "" {
		page.PendingOwner = ""
		page.Updated = runtime.ChainHeight()
		recordAction(caller, "OfferTransfer")
		return
	}
	if !newOwner.IsValid() {
		panic("invalid new owner address")
	}
	if newOwner == page.Owner {
		panic("new owner is already the page owner")
	}
	if len(ownerPages(newOwner)) >= MaxPagesPerOwner {
		panic("recipient already has max pages")
	}
	requireSinglePortfolio(newOwner, page.Type, page.Handle)
	if tipjar.EscrowBalancePage(page.Owner, page.Handle) > 0 {
		panic("cannot transfer page while campaign funds are held in escrow")
	}
	if tipjar.IsPaidOutPage(page.Owner, page.Handle) {
		panic("cannot transfer page after campaign payout")
	}
	if tipjar.EscrowBalancePage(newOwner, page.Handle) > 0 || tipjar.IsPaidOutPage(newOwner, page.Handle) {
		panic("recipient already has an active or completed campaign jar for this handle")
	}
	page.PendingOwner = newOwner
	page.Updated = runtime.ChainHeight()
	recordAction(caller, "OfferTransfer")
}

// AcceptTransfer completes a pending ownership transfer. Caller must be the
// designated PendingOwner.
func AcceptTransfer(cur realm, handle string) {
	caller := requireUserCaller(cur)
	page := getPage(strings.TrimSpace(handle))
	if page == nil {
		panic("page not found: " + handle)
	}
	if page.PendingOwner == "" || page.PendingOwner != caller {
		panic("unauthorized: caller is not the pending owner")
	}
	if len(ownerPages(caller)) >= MaxPagesPerOwner {
		panic("caller already has max pages")
	}
	requireSinglePortfolio(caller, page.Type, page.Handle)
	if tipjar.EscrowBalancePage(page.Owner, page.Handle) > 0 {
		panic("cannot transfer page while campaign funds are held in escrow")
	}
	if tipjar.IsPaidOutPage(page.Owner, page.Handle) {
		panic("cannot transfer page after campaign payout")
	}
	if tipjar.EscrowBalancePage(caller, page.Handle) > 0 || tipjar.IsPaidOutPage(caller, page.Handle) {
		panic("caller already has an active or completed campaign jar for this handle")
	}

	oldOwner := page.Owner
	removeOwnerPage(oldOwner, page.Handle)
	addOwnerPage(caller, page.Handle, !byOwner.Has(caller.String()))

	page.Owner = caller
	page.PendingOwner = ""
	page.Editors = avl.Tree{}
	// R-01: Strip any prior owner's beneficiary= from tipjar/donate slots before re-syncing.
	for i := range page.Slots {
		if page.Slots[i].Kind == "tipjar" || page.Slots[i].Kind == "donate" {
			page.Slots[i].Cfg = stripBeneficiaryFromSlotCfg(page.Slots[i].Cfg)
		}
	}
	page.Updated = runtime.ChainHeight()
	syncPageHostHooks(cur, page)
	recordAction(caller, "AcceptTransfer")
}

// --- Read-only functions (safe for qeval) ---

// Validate parses a Croftfile and validates every slot against its registered
// widget kind. Returns "ok" or a newline-separated list of human-readable errors.
func Validate(src string) string {
	_, errs := validateSpec(src)
	if len(errs) == 0 {
		return "ok"
	}
	return strings.Join(errs, "\n")
}

// Catalog returns a plain-text catalog of all active widget kinds, tiers, and descriptions.
func Catalog() string {
	var b strings.Builder
	kinds.Iterate("", "", func(key string, val any) bool {
		entry := val.(*KindEntry)
		if entry.Disabled {
			return false
		}
		b.WriteString(entry.Kind)
		b.WriteString(" [")
		b.WriteString(entry.Tier)
		b.WriteString("] — ")
		b.WriteString(entry.Description)
		b.WriteByte('\n')
		return false
	})
	return b.String()
}

// PageOf returns the primary handle owned by owner (bech32 address string), or "".
func PageOf(owner string) string {
	v := byOwner.Get(owner)
	if v == nil {
		return ""
	}
	return v.(string)
}

// PagesOf returns all handles owned by owner, newline-separated.
func PagesOf(owner string) string {
	v := pagesByOwner.Get(owner)
	if v == nil {
		return ""
	}
	list := v.([]string)
	return strings.Join(list, "\n")
}

// OwnerOf returns the bech32 address of handle's owner, or "".
func OwnerOf(handle string) string {
	page := getPage(handle)
	if page == nil {
		return ""
	}
	return page.Owner.String()
}

// PortfolioOf returns the slug of owner's existing portfolio page, or "" if none.
// Each wallet is allowed at most 1 portfolio page.
func PortfolioOf(owner string) string {
	addr := address(strings.TrimSpace(owner))
	if !addr.IsValid() {
		return ""
	}
	for _, h := range ownerPages(addr) {
		p := getPage(h)
		if p != nil && (p.Type == "" || p.Type == croftkit.PageTypePortfolio) {
			return p.Handle
		}
	}
	return ""
}

func requireSinglePortfolio(owner address, pageType, targetHandle string) {
	if pageType != "" && pageType != croftkit.PageTypePortfolio {
		return
	}
	existing := PortfolioOf(owner.String())
	if existing != "" && existing != targetHandle {
		panic("you already have a portfolio page ('" + existing + "') — each creator can have at most 1 portfolio page")
	}
}

// PendingOwnerOf returns the pending transfer recipient for handle, or "".
func PendingOwnerOf(handle string) string {
	page := getPage(handle)
	if page == nil {
		return ""
	}
	return page.PendingOwner.String()
}

// ProfileOf returns "displayName | avatarURL" for addr, or "" if no profile is set.
func ProfileOf(addr string) string {
	v := profiles.Get(strings.TrimSpace(addr))
	if v == nil {
		return ""
	}
	p := v.(*Profile)
	return p.DisplayName + " | " + p.AvatarURL
}

// DisplayNameOf returns the optional display name for addr, or "".
func DisplayNameOf(addr string) string {
	v := profiles.Get(strings.TrimSpace(addr))
	if v == nil {
		return ""
	}
	return v.(*Profile).DisplayName
}

// AvatarOf returns the resolved avatar URL for addr, or "".
func AvatarOf(addr string) string {
	v := profiles.Get(strings.TrimSpace(addr))
	if v == nil {
		return ""
	}
	return v.(*Profile).AvatarURL
}

// IsEditor reports whether addr has editor permissions on handle.
func IsEditor(handle, addr string) bool {
	page := getPage(handle)
	if page == nil {
		return false
	}
	return page.Editors.Has(addr)
}

// Croftfile exports the canonical Croftfile for a visible page, or "" if not found/hidden.
func Croftfile(handle string) string {
	page := getPage(handle)
	if page == nil || page.Hidden {
		return ""
	}
	return croftkit.Format(croftkit.Spec{
		Title:       page.Title,
		Type:        page.Type,
		Tags:        page.Tags,
		Theme:       page.Theme,
		Icon:        page.Icon,
		Avatar:      page.AvatarURL,
		Cover:       page.CoverURL,
		ButtonStyle: page.ButtonStyle,
		Accent:      page.Accent,
		LinkColor:   page.LinkColor,
		CardStyle:    page.CardStyle,
		WidgetEmojis: page.WidgetEmojis,
		Slots:       page.Slots,
	})
}

// --- Internal helpers ---

func requireUserCaller(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	return caller.Address()
}

func requireOwnedPage(caller address) *Page {
	h := PageOf(caller.String())
	if h == "" {
		panic("caller does not own a Croft page; call Claim first")
	}
	page := getPage(h)
	if page == nil || page.Owner != caller {
		panic("unauthorized: caller is not the page owner")
	}
	return page
}

func requireOwnedPageByHandle(caller address, handle string) *Page {
	h := strings.TrimSpace(handle)
	page := getPage(h)
	if page == nil {
		panic("page not found: " + h)
	}
	if page.Owner != caller {
		panic("unauthorized: caller is not the page owner")
	}
	return page
}

func requireEditablePage(caller address, handle string) *Page {
	h := strings.TrimSpace(handle)
	page := getPage(h)
	if page == nil {
		panic("page not found: " + h)
	}
	if page.Owner != caller && !page.Editors.Has(caller.String()) {
		panic("unauthorized: caller is not the page owner or an editor")
	}
	return page
}

func getProfile(addr address) *Profile {
	v := profiles.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Profile)
}

func effectiveAvatar(page *Page) string {
	if page != nil && page.AvatarURL != "" {
		return page.AvatarURL
	}
	if page != nil {
		if prof := getProfile(page.Owner); prof != nil && prof.AvatarURL != "" {
			return prof.AvatarURL
		}
	}
	return ""
}

func getPage(handle string) *Page {
	v := pages.Get(handle)
	if v == nil {
		return nil
	}
	return v.(*Page)
}

func getOrCreatePage(caller address) *Page {
	if h := PageOf(caller.String()); h != "" {
		return getPage(h)
	}
	return createPage(caller, makeAddressAlias(caller), true)
}

func createPage(owner address, handle string, setPrimary bool) *Page {
	if pages.Has(handle) {
		panic("page handle already exists: " + handle)
	}
	now := runtime.ChainHeight()
	page := &Page{
		Handle:      handle,
		Owner:       owner,
		Type:        croftkit.DefaultPageType,
		Theme:       croftkit.DefaultTheme,
		ButtonStyle: croftkit.DefaultButtonStyle,
		Accent:      croftkit.DefaultAccent,
		LinkColor:   croftkit.DefaultAccent,
		CardStyle:    croftkit.DefaultCardStyle,
		WidgetEmojis: croftkit.DefaultWidgetEmojis,
		Created:     now,
		Updated:     now,
	}
	pages.Set(handle, page)
	addOwnerPage(owner, handle, setPrimary)
	pageOrder = append(pageOrder, handle)
	return page
}

func ownerPages(owner address) []string {
	v := pagesByOwner.Get(owner.String())
	if v == nil {
		return nil
	}
	return v.([]string)
}

func addOwnerPage(owner address, handle string, setPrimary bool) {
	list := ownerPages(owner)
	list = append(list, handle)
	pagesByOwner.Set(owner.String(), list)
	if setPrimary || !byOwner.Has(owner.String()) {
		byOwner.Set(owner.String(), handle)
	}
}

func removeOwnerPage(owner address, handle string) {
	list := ownerPages(owner)
	next := make([]string, 0, len(list))
	for _, h := range list {
		if h != handle {
			next = append(next, h)
		}
	}
	if len(next) == 0 {
		pagesByOwner.Remove(owner.String())
		byOwner.Remove(owner.String())
		return
	}
	pagesByOwner.Set(owner.String(), next)
	if PageOf(owner.String()) == handle {
		byOwner.Set(owner.String(), next[0])
	}
}

func getActiveKind(kind string) *KindEntry {
	v := kinds.Get(kind)
	if v == nil {
		return nil
	}
	entry := v.(*KindEntry)
	if entry.Disabled {
		return nil
	}
	return entry
}

func ownsNamespace(caller address, handle string) bool {
	if handle == caller.String() {
		return true
	}
	data, isCurrent := susers.ResolveName(handle)
	if data == nil || !isCurrent {
		return false
	}
	return data.Addr() == caller
}

// requireSlugNotSquatted prevents claiming a flat slug that is already registered
// to a different owner in gno.land/r/sys/users.
func requireSlugNotSquatted(caller address, slug string) {
	lower := strings.ToLower(slug)
	if addr := address(lower); addr.IsValid() && addr != caller {
		panic("slug '" + slug + "' is another user's wallet address")
	}
	if data, isCurrent := susers.ResolveName(slug); data != nil && isCurrent && data.Addr() != caller {
		panic("slug '" + slug + "' is reserved by its registered Gno.land namespace owner")
	}
	if lower != slug {
		if data, isCurrent := susers.ResolveName(lower); data != nil && isCurrent && data.Addr() != caller {
			panic("slug '" + slug + "' is reserved by its registered Gno.land namespace owner")
		}
	}
}

// requireNoFundingChangeByEditor prevents delegated editors from adding, removing,
// or altering tipjar/donate funding slots (beneficiary, goal, amounts) on a page.
func requireNoFundingChangeByEditor(caller address, page *Page, newSlots []croftkit.Slot) {
	if caller == page.Owner {
		return
	}
	var oldFunding []croftkit.Slot
	for _, s := range page.Slots {
		if s.Kind == "tipjar" || s.Kind == "donate" {
			oldFunding = append(oldFunding, s)
		}
	}
	var nextFunding []croftkit.Slot
	for _, s := range newSlots {
		if s.Kind == "tipjar" || s.Kind == "donate" {
			nextFunding = append(nextFunding, s)
		}
	}
	if len(oldFunding) != len(nextFunding) {
		panic("unauthorized: only the page owner may modify tipjar or donate funding configuration")
	}
	for i := range oldFunding {
		if oldFunding[i].Kind != nextFunding[i].Kind || strings.TrimSpace(oldFunding[i].Cfg) != strings.TrimSpace(nextFunding[i].Cfg) {
			panic("unauthorized: only the page owner may modify tipjar or donate funding configuration")
		}
	}
}

func makeAddressAlias(caller address) string {
	s := caller.String()
	if len(s) >= 10 {
		alias := s[:10]
		if !pages.Has(alias) {
			return alias
		}
	}
	if !pages.Has(s) {
		return s
	}
	base := s
	if len(base) > 34 {
		base = base[:34]
	}
	for i := 2; i < 1000; i++ {
		cand := base + "-" + strconv.Itoa(i)
		if !pages.Has(cand) {
			return cand
		}
	}
	panic("unable to allocate unique address alias")
}

func validateHandleChars(h string) error {
	if len(h) < 3 || len(h) > 40 {
		return errMsg("handle length must be 3..40 characters")
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		if !isLower && !isDigit && c != '-' && c != '_' {
			return errMsg("handle may contain only lowercase letters, digits, '-', '_'")
		}
	}
	// Reserve built-in route prefixes so pages cannot shadow realm routes.
	switch h {
	case "start", "build", "catalog", "metrics", "edit", "source", "dir":
		return errMsg("handle is reserved")
	}
	return nil
}

func validateSpec(src string) (croftkit.Spec, []string) {
	spec, err := croftkit.Parse(src)
	if err != nil {
		return croftkit.Spec{}, []string{err.Error()}
	}
	var errs []string
	for i, slot := range spec.Slots {
		entry := getActiveKind(slot.Kind)
		if entry == nil {
			errs = append(errs, "slot "+strconv.Itoa(i+1)+": unknown or disabled widget kind '"+slot.Kind+"'")
			continue
		}
		if err := safeValidateCfg(entry.W, slot.Cfg); err != nil {
			errs = append(errs, "slot "+strconv.Itoa(i+1)+" ("+slot.Kind+"): "+err.Error())
		}
	}
	return spec, errs
}

type simpleErr string

func (e simpleErr) Error() string { return string(e) }
func errMsg(s string) error       { return simpleErr(s) }

func rootHandleOf(owner address) string {
	base := PageOf(owner.String())
	if base == "" {
		return makeAddressAlias(owner)
	}
	if idx := strings.IndexByte(base, '/'); idx > 0 {
		return base[:idx]
	}
	return base
}

// SetStudioURL updates the Croft Studio link shown on the :build redirect page (admin only).
func SetStudioURL(cur realm, url string) {
	caller := requireAdmin(cur)
	u := strings.TrimSpace(url)
	if u == "" || len(u) > croftkit.MaxURLBytes {
		panic("studio URL is empty or too long")
	}
	if err := croftkit.CheckPrintableSingleLine(u); err != nil {
		panic("invalid studio URL: " + err.Error())
	}
	if strings.ContainsAny(u, " \t\"'<>()\\@") {
		panic("studio URL contains invalid characters")
	}
	if strings.HasPrefix(u, "https://") {
		if _, err := croftkit.ValidateHTTPSURL(u); err != nil {
			panic("invalid studio URL: " + err.Error())
		}
	} else if !isLocalDevURL(u) {
		panic("studio URL must start with https:// or http://localhost")
	}
	studioURL = u
	recordAction(caller, "SetStudioURL")
}

func claimDisplayName(caller address, name string) *Profile {
	lower := strings.ToLower(name)
	if strings.HasPrefix(lower, "@") {
		panic("username cannot start with '@'")
	}
	if addr := address(lower); addr.IsValid() && addr != caller {
		panic("username cannot impersonate another gno address")
	}
	if data, isCurrent := susers.ResolveName(name); data != nil && isCurrent && data.Addr().IsValid() && data.Addr() != caller {
		panic("username '" + name + "' is already registered in r/sys/users by another address")
	}
	if lower != name {
		if data, isCurrent := susers.ResolveName(lower); data != nil && isCurrent && data.Addr().IsValid() && data.Addr() != caller {
			panic("username '" + name + "' is already registered in r/sys/users by another address")
		}
	}
	if existing := usernames.Get(lower); existing != nil && existing.(string) != caller.String() {
		panic("username '" + name + "' is already taken")
	}
	prof := getProfile(caller)
	if prof == nil {
		prof = &Profile{}
	} else if old := strings.ToLower(strings.TrimSpace(prof.DisplayName)); old != "" && old != lower {
		if prevOwner := usernames.Get(old); prevOwner != nil && prevOwner.(string) == caller.String() {
			usernames.Remove(old)
		}
	}
	prof.DisplayName = name
	usernames.Set(lower, caller.String())
	return prof
}

func syncPageHostHooks(cur realm, page *Page) {
	if page.Type == croftkit.PageTypeCommunity {
		feed.EnableCommunityFromHost(cross(cur), page.Owner, page.Handle)
	}
	hasTipjar := false
	for _, s := range page.Slots {
		if s.Kind == "tipjar" || s.Kind == "donate" {
			hasTipjar = true
			tipjar.SyncGoalCapFromHost(cross(cur), page.Owner, page.Handle, s.Cfg)
		}
		if s.Kind == "poll" && strings.TrimSpace(s.Cfg) != "" {
			poll.SyncFromHost(cross(cur), page.Owner, page.Handle, s.Cfg)
		}
		if s.Kind == "rsvp" {
			rsvp.SyncFromHost(cross(cur), page.Owner, page.Handle, page.Title, s.Cfg)
		}
	}
	if !hasTipjar {
		tipjar.SyncGoalCapFromHost(cross(cur), page.Owner, page.Handle, "")
	}
}

func touchPage(page *Page) {
	page.PendingOwner = ""
	page.Updated = runtime.ChainHeight()
}

func safeValidateCfg(w croftkit.Widget, cfg string) (retErr error) {
	if w == nil {
		return errMsg("widget is nil")
	}
	panicked := revive(func() {
		defer func() {
			if recover() != nil {
				retErr = errMsg("widget ValidateCfg panicked")
			}
		}()
		retErr = w.ValidateCfg(cfg)
	})
	if panicked != nil {
		return errMsg("widget ValidateCfg panicked")
	}
	return retErr
}

func stripBeneficiaryFromSlotCfg(cfg string) string {
	parts := strings.Split(cfg, ";")
	var kept []string
	for _, p := range parts {
		trimmed := strings.TrimSpace(p)
		if trimmed == "" {
			continue
		}
		if strings.HasPrefix(strings.ToLower(trimmed), "beneficiary=") {
			continue
		}
		kept = append(kept, trimmed)
	}
	return strings.Join(kept, " ; ")
}

func isLocalDevURL(u string) bool {
	if strings.Contains(u, "@") {
		return false
	}
	for _, prefix := range []string{"http://localhost", "http://127.0.0.1"} {
		if u == prefix || strings.HasPrefix(u, prefix+":") || strings.HasPrefix(u, prefix+"/") {
			return true
		}
	}
	return false
}

// EditorsOf returns a comma-separated list of editor addresses for handle.
func EditorsOf(handle string) string {
	page := getPage(handle)
	if page == nil {
		return ""
	}
	var out []string
	page.Editors.Iterate("", "", func(key string, _ any) bool {
		out = append(out, key)
		return false
	})
	return strings.Join(out, ",")
}
