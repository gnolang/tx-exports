package croft

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

// renderStart renders Croft's guided onboarding flow (:start).
func renderStart() string {
	var b strings.Builder
	b.WriteString("# " + inlineCroftIcon() + " Welcome to Croft\n\n")
	b.WriteString("Croft is a community-first on-chain space on Gno.land. You **never** need to create a portfolio to participate — any Adena wallet can join communities, RSVP to events, vote in polls, sign guestbooks, and send tips right away.\n\n")
	b.WriteString("> [!TIP]\n> **New to Croft?** Start by setting your display name & avatar in Step 1 (takes 1 transaction). Your name and PFP will immediately appear when you comment, sign guestbooks, donate, or RSVP across every Croft page.\n\n")

	// Step 1: Optional Profile & Visual Avatar Picker
	b.WriteString("## 1. Set your username & avatar (optional)\n\n")
	b.WriteString("Set your on-chain username below, or pick any built-in avatar (zero hosting needed).\n\n")
	b.WriteString(gnoButton(txlink.NewLink("SetUsername").URL(), "Set username", "success"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(txlink.NewLink("SetAvatar").AddArgs("avatar", "default").URL(), "Use default avatar", "outline"))
	b.WriteString("\n\n")

	b.WriteString("### Built-in Avatars\n\n")
	b.WriteString("<gno-columns>\n\n")
	for _, id := range croftkit.MaleAvatarPresets() {
		lbl := croftkit.AvatarLabel(id)
		b.WriteString("![" + lbl + "](" + croftkit.PresetAvatarURL(id) + ")\n\n")
		b.WriteString(gnoButton(txlink.NewLink("SetAvatar").AddArgs("avatar", strings.ToLower(lbl)).URL(), "Use "+lbl, "outline"))
		b.WriteString("\n\n")
	}
	b.WriteString("<gno-columns-sep />\n\n")
	for _, id := range croftkit.FemaleAvatarPresets() {
		lbl := croftkit.AvatarLabel(id)
		b.WriteString("![" + lbl + "](" + croftkit.PresetAvatarURL(id) + ")\n\n")
		b.WriteString(gnoButton(txlink.NewLink("SetAvatar").AddArgs("avatar", strings.ToLower(lbl)).URL(), "Use "+lbl, "outline"))
		b.WriteString("\n\n")
	}
	b.WriteString("</gno-columns>\n\n")

	// Step 2: Launch any page type directly
	b.WriteString("## 2. Launch a page in Croft Studio (optional)\n\n")
	b.WriteString("> [!TIP]\n> **Pick a starter template or blank canvas below** — each button opens **Croft Studio** pre-loaded for that page type so you can customize visually (or prompt an AI agent via `gnomcp`) and publish on-chain in one signature.\n\n")
	writeQuickCreateButtons(&b)
	b.WriteString("\n\n")

	// Step 3: Jump straight into communities
	b.WriteString("## 3. Or jump straight in\n\n")
	b.WriteString(gnoButton(relativeRealmPath+":dir/community", "🏛️ Browse Communities", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":dir/event", "📅 Upcoming Events", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":dir/active", "🔥 Most Active", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(studioURL, "🚀 Open Croft Studio", "outline"))
	b.WriteString("\n\n---\n")
	b.WriteString("[← Home](" + relativeRealmPath + ") · [Directory](" + relativeRealmPath + ":dir) · [Widget catalog](" + relativeRealmPath + ":catalog) · [Metrics](" + relativeRealmPath + ":metrics)\n")
	return b.String()
}

// renderBuild redirects builders to Croft Studio (Visual Drag & Drop + AI Agent / gnomcp).
// gnoweb is strictly for hosting & viewing published on-chain pages.
func renderBuild() string {
	var b strings.Builder
	b.WriteString("# " + inlineCroftIcon() + " Build on Croft Studio\n\n")
	b.WriteString("Building and editing Croft pages now happens exclusively in **Croft Studio** — either visually with Drag & Drop or by prompting an **AI agent powered by `gnomcp`**. Your finished page compiles to a Croftfile and publishes on-chain in **1 Adena signature**, where `gnoweb` renders and hosts it permanently.\n\n")

	b.WriteString("<gno-frame>\n\n")
	b.WriteString("### Launch Croft Studio\n\n")
	b.WriteString("- **Visual Drag & Drop:** Pick a page type, customize your color palette, drag-reorder widgets, and inspect the live `gnoweb` preview before signing.\n")
	b.WriteString("- **AI Agents (`gnomcp`):** Describe the page you want in plain English — your AI agent writes and validates the Croftfile via `gnomcp` and publishes it on-chain in 1 transaction.\n\n")
	b.WriteString(gnoButton(studioURL, "🚀 Open Croft Studio", "success"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":start", "Set username & avatar", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":dir", "Explore directory", "outline"))
	b.WriteString("\n\n</gno-frame>\n\n")

	b.WriteString("> [!TIP]\n")
	b.WriteString("> **Using an AI agent with `gnomcp`?** Point your agent at `agent/SKILL.md` and call `PublishCroftfile(slug, croftfile)` on `gno.land/r/nym-croft001/croft/v1` to publish any page in a single transaction.\n\n")

	b.WriteString("### Direct Realm Endpoints (for AI Agents & Advanced Users)\n\n")
	b.WriteString(gnoButton(txlink.NewLink("PublishCroftfile").URL(), "PublishCroftfile", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(txlink.NewLink("SetUsername").URL(), "Set username", "outline"))
	b.WriteString("\n\n---\n")
	b.WriteString("[← Home](" + relativeRealmPath + ") · [Guided start](" + relativeRealmPath + ":start) · [Widget catalog](" + relativeRealmPath + ":catalog) · [Metrics](" + relativeRealmPath + ":metrics)\n")
	return b.String()
}

func writeQuickCreateButtons(b *strings.Builder) {
	first := true
	for _, pt := range croftkit.AllPageTypes() {
		if pt == croftkit.PageTypeProject {
			continue
		}
		if !first {
			b.WriteByte(' ')
		}
		first = false
		u := studioURL + "?type=" + pt + "&template=1"
		b.WriteString(gnoButton(u, croftkit.PageTypeLabel(pt), "success"))
	}
	b.WriteString("\n\n**Project page templates:**\n\n")
	for i, pv := range croftkit.ProjectTemplateVariants() {
		if i > 0 {
			b.WriteByte(' ')
		}
		u := studioURL + "?type=project:" + pv + "&template=1"
		b.WriteString(gnoButton(u, croftkit.ProjectTemplateLabel(pv), "outline"))
	}
	b.WriteString("\n\n**Or start completely blank (0 prefilled widgets — build to your taste):**\n\n")
	for i, pt := range croftkit.AllPageTypes() {
		if i > 0 {
			b.WriteByte(' ')
		}
		u := studioURL + "?type=" + pt
		b.WriteString(gnoButton(u, "✨ Blank "+croftkit.PageTypeLabel(pt), "outline"))
	}
}

func writeWidgetTips(b *strings.Builder) {
	b.WriteString("> [!TIP]\n")
	b.WriteString("> **Widget config quick reference** (leave `cfg` blank for `feed`, `poll`, `rsvp`):\n")
	b.WriteString("> - `bio`: Plain markdown text\n")
	b.WriteString("> - `links`: `GitHub=https://github.com/you ; Docs=https://docs.gno.land`\n")
	b.WriteString("> - `hero`: `Headline :: Subtitle :: Button=https://url :: Status`\n")
	b.WriteString("> - `donate` / `tipjar`: `amounts=1,5` (or campaign: `amounts=10,25,50 ; goal=50 ; label=My Goal`)\n")
	b.WriteString("> - `guestbook`: `max=200`\n")
	b.WriteString("> - `roadmap`: `[done] MVP ; [active] Testnet ; [planned] Mainnet`\n")
	b.WriteString("> - `faq`: `Question? :: Answer. ; Second Q? :: Second answer.`\n\n")
}

func writeAddWidgetButtons(b *strings.Builder, prefillHandle string) {
	coreButtons := []struct {
		kind, label, cfg string
	}{
		{"hero", "+ Hero", ""},
		{"bio", "+ Bio", ""},
		{"links", "+ Links", ""},
		{"experience", "+ Experience", ""},
		{"schedule", "+ Schedule", ""},
		{"services", "+ Services", ""},
		{"showcase", "+ Showcase", ""},
		{"roadmap", "+ Roadmap", ""},
		{"faq", "+ FAQ", ""},
		{"callout", "+ Callout", ""},
		{"code", "+ Code", ""},
		{"guestbook", "+ Guestbook", "max=200"},
		{"tipjar", "+ Tip jar", "amounts=1,5"},
		{"donate", "+ Donate", "amounts=1,5"},
		{"feed", "+ Feed", ""},
		{"poll", "+ Poll", ""},
		{"rsvp", "+ RSVP", ""},
	}
	for i, cb := range coreButtons {
		if i > 0 {
			b.WriteByte(' ')
		}
		link := txlink.NewLink("AddSlotFor")
		if prefillHandle != "" {
			link = link.AddArgs("handle", prefillHandle)
		}
		link = link.AddArgs("kind", cb.kind)
		if cb.cfg != "" {
			link = link.AddArgs("cfg", cb.cfg)
		}
		b.WriteString(gnoButton(link.URL(), cb.label, "outline"))
	}
}

// renderEdit renders owner controls for a page (Blueprint §5.1).
func renderEdit(handle string) string {
	page := getPage(handle)
	if page == nil {
		return "# Page not found\n\nNo Croft page exists at " + croftkit.SanitizeCodeSpan(handle, 64) + ".\n\n" + gnoButton(studioURL, "🚀 Open Croft Studio", "success")
	}

	editURL := studioURL + "?edit=" + page.Handle
	var b strings.Builder
	b.WriteString("# 🛠️ Edit: ")
	b.WriteString(croftkit.SanitizeInline(page.Handle))
	b.WriteString("\n\n")
	b.WriteString("Editing Croft pages happens in **Croft Studio** (Visual Drag & Drop + Live Preview) or via an **AI agent powered by `gnomcp`**.\n\n")

	b.WriteString("<gno-frame>\n\n")
	b.WriteString("### Open in Croft Studio\n\n")
	b.WriteString("Your current on-chain Croftfile for `" + croftkit.SanitizeInline(page.Handle) + "` loads automatically in Croft Studio. Reorder widgets, customize colors or emojis, and publish your update in one signature.\n\n")
	b.WriteString(gnoButton(editURL, "🚀 Edit in Croft Studio", "success"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":"+page.Handle, "← View page", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":source:"+page.Handle, "View Croftfile", "outline"))
	b.WriteString("\n\n</gno-frame>\n\n")

	b.WriteString("> [!TIP]\n")
	b.WriteString("> **Using an AI agent with `gnomcp`?** Call `PublishCroftfile(\"" + croftkit.SanitizeInline(page.Handle) + "\", src)` on `gno.land/r/nym-croft001/croft/v1` to update this page in place.\n\n")

	if page.Type == croftkit.PageTypeCommunity {
		const feedRealmPath = "gno.land/r/nym-croft001/feed/v1"
		b.WriteString("## Community members\n\n")
		b.WriteString("_Approve members by username or g1... address to post updates in this community feed (owner-only)._\n\n")
		b.WriteString(gnoButton(txlink.NewLink("AddCommunityMember").AddArgs("handle", page.Handle).URL(), "+ Add member", "outline"))
		b.WriteByte(' ')
		b.WriteString(gnoButton(txlink.NewLink("RemoveCommunityMember").AddArgs("handle", page.Handle).URL(), "Remove member", "outline"))
		b.WriteByte(' ')
		b.WriteString(gnoButton(txlink.Realm(feedRealmPath).NewLink("SetCommunityMode").AddArgs("pageID", page.Handle, "enabled", "true", "openPosting", "true").URL(), "Allow open posting", "outline"))
		b.WriteString("\n\n")
	}

	b.WriteString("## Ownership & visibility\n\n")
	b.WriteString("_Owner: `" + page.Owner.String() + "`_\n\n")
	b.WriteString(gnoButton(txlink.NewLink("AddEditor").AddArgs("handle", page.Handle).URL(), "+ Add co-editor", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(txlink.NewLink("OfferTransfer").AddArgs("handle", page.Handle).URL(), "Offer ownership transfer", "outline"))
	b.WriteByte(' ')
	if page.Hidden {
		b.WriteString(gnoButton(txlink.NewLink("SetHiddenFor").AddArgs("handle", page.Handle, "hidden", "false").URL(), "Republish page", "success"))
	} else {
		b.WriteString(gnoButton(txlink.NewLink("SetHiddenFor").AddArgs("handle", page.Handle, "hidden", "true").URL(), "Unpublish page", "caution outline"))
	}
	b.WriteString("\n\n---\n")
	b.WriteString("[View page](" + relativeRealmPath + ":" + page.Handle + ") · [Croftfile](" + relativeRealmPath + ":source:" + page.Handle + ") · [Widget catalog](" + relativeRealmPath + ":catalog)\n")
	return b.String()
}

// formatCommunityWidgetTitle strips any creator address or namespace prefix
// (e.g. "g1e8tw...8acy.countdown" -> "Countdown") so catalog cards lead with
// the widget name rather than the creator's address.
func formatCommunityWidgetTitle(kind string) string {
	slug := kind
	if dot := strings.IndexByte(slug, '.'); dot >= 0 && dot+1 < len(slug) {
		slug = slug[dot+1:]
	}
	parts := strings.FieldsFunc(slug, func(r rune) bool {
		return r == '-' || r == '_' || r == '.'
	})
	if len(parts) == 0 {
		return croftkit.SanitizeInline(kind)
	}
	for i, part := range parts {
		if len(part) > 0 && part[0] >= 'a' && part[0] <= 'z' {
			parts[i] = string(part[0]-('a'-'A')) + part[1:]
		}
	}
	return croftkit.SanitizeInline(strings.Join(parts, " "))
}

func renderCatalog() string {
	var b strings.Builder
	b.WriteString("# " + inlineCroftIcon() + " Croft Widget Catalog\n\n")
	b.WriteString("Intrinsic widgets built into Croft and third-party widgets registered on-chain by the community.\n\n")

	var external []*KindEntry
	b.WriteString("## Intrinsic widgets\n\n")
	b.WriteString("_Built into Croft — statically imported core widgets (`core`, 4 KB budget)._\n\n")
	b.WriteString("| Widget | Budget | Description |\n")
	b.WriteString("|---|---|---|\n")
	kinds.Iterate("", "", func(_ string, val any) bool {
		entry := val.(*KindEntry)
		if entry.Disabled {
			return false
		}
		if entry.Tier != croftkit.TierCore {
			external = append(external, entry)
			return false
		}
		budget := croftkit.BudgetForTier(entry.Tier).MaxBytes
		desc := strings.ReplaceAll(croftkit.SanitizeInline(entry.Description), "|", `\|`)
		b.WriteString("| `" + entry.Kind + "` | " + strconv.Itoa(budget) + " B | " + desc + " |\n")
		return false
	})

	b.WriteString("\n## Community widgets\n\n")
	b.WriteString("_Third-party widgets registered on-chain by the community (`verified` 2 KB · `community` 1 KB, sandboxed)._\n\n")
	if len(external) == 0 {
		b.WriteString("_No community widgets registered yet._\n\n")
	} else {
		for _, entry := range external {
			budget := croftkit.BudgetForTier(entry.Tier).MaxBytes
			title := formatCommunityWidgetTitle(entry.Kind)
			b.WriteString("<gno-frame>\n\n")
			b.WriteString("**" + title + "** · `" + entry.Tier + "` · `" + strconv.Itoa(budget) + " B`\n\n")
			b.WriteString(croftkit.SanitizeInline(entry.Description) + "\n\n")
			if strings.HasPrefix(entry.Source, "gno.land/") {
				rel := strings.TrimPrefix(entry.Source, "gno.land")
				b.WriteString("[View source](" + rel + ")\n\n")
			}
			b.WriteString("</gno-frame>\n\n")
		}
	}

	b.WriteString("## Trust tiers\n\n")
	b.WriteString("- **`core`** (4 KB): Intrinsic first-party widgets imported statically; buttons built only from validated owner config.\n")
	b.WriteString("- **`verified`** (2 KB): Community widgets reviewed by Croft maintainers; `<gno-button>`, txlinks, and raw HTML escaped.\n")
	b.WriteString("- **`community`** (1 KB): Unreviewed community widgets; strict sanitization inside a `<gno-foreign>` sandbox box.\n\n")

	b.WriteString("[← Back to Croft](" + relativeRealmPath + ") · [Get started](" + relativeRealmPath + ":start) · [Build yours](" + relativeRealmPath + ":build) · [Metrics](" + relativeRealmPath + ":metrics)\n")
	return b.String()
}

func gnoButton(href, label, variant string) string {
	if variant == "" {
		return `<gno-button href="` + href + `" label="` + label + `" />`
	}
	return `<gno-button href="` + href + `" label="` + label + `" variant="` + variant + `" />`
}

func inlineCroftIcon() string {
	return "[![Croft](" + croftkit.CroftIconURL + ")](" + relativeRealmPath + ")"
}
