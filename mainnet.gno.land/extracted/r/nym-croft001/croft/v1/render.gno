package croft

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/guestbook/v1"
	"gno.land/r/nym-croft001/poll/v1"
	"gno.land/r/nym-croft001/rsvp/v1"
	"gno.land/r/nym-croft001/tipjar/v1"
)

const relativeRealmPath = "/r/nym-croft001/croft/v1"

// Render serves Croft's gnoweb routes:
//   - ""                landing page + live metrics + category browse + latest 10 visible pages
//   - "build"           browser builder UI + 1-click starter templates
//   - "dir"             directory (all visible pages, recently updated)
//   - "dir/active"      external pages ranked by visitor interactions
//   - "dir/<type>"      directory filtered by page type
//   - "dir/tag/<tag>"   directory filtered by tag
//   - "edit:<handle>"   owner/editor controls (reorder, remove, editors, transfer)
//   - "catalog"         all registered widget kinds & trust tiers
//   - "metrics"         detailed retention metrics table
//   - "source:<handle>" canonical Croftfile + fork button
//   - "<handle>"        rendered on-chain page
func Render(path string) string {
	switch {
	case path == "":
		return renderLanding()
	case path == "start":
		return renderStart()
	case path == "build":
		return renderBuild()
	case path == "dir":
		return renderDirectory("")
	case strings.HasPrefix(path, "dir/"):
		return renderDirectory(strings.TrimPrefix(path, "dir/"))
	case path == "catalog":
		return renderCatalog()
	case path == "metrics":
		return renderMetrics()
	case strings.HasPrefix(path, "edit:"):
		return renderEdit(strings.TrimPrefix(path, "edit:"))
	case strings.HasPrefix(path, "source:"):
		return renderSource(strings.TrimPrefix(path, "source:"))
	default:
		return renderPage(path)
	}
}

func renderLanding() string {
	var b strings.Builder
	b.WriteString("# " + inlineCroftIcon() + " Croft\n\n")
	b.WriteString("<gno-frame>\n\n")
	b.WriteString("On-chain spaces for **communities, events, projects, campaigns & portfolios** on Gno.land. Join and participate immediately — no portfolio required, zero hosting, source one click away, and third-party widgets sandboxed by tier.\n\n")

	b.WriteString(gnoButton(relativeRealmPath+":start", "Get started", "success"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":dir", "Explore directory", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(studioURL, "🚀 Open Croft Studio", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":catalog", "Widget catalog", "outline"))
	b.WriteByte(' ')
	b.WriteString(gnoButton(relativeRealmPath+":metrics", "Live metrics", "outline"))
	b.WriteString("\n\n</gno-frame>\n\n")

	_, visible, externalVisible := countPageBreakdown()
	gbSigns, _ := guestbook.Stats()
	tipCount, _, _ := tipjar.Stats()
	pollVotes, _ := poll.Stats()
	rsvpCount, _ := rsvp.Stats()
	b.WriteString("**Live pages:** ")
	b.WriteString(strconv.Itoa(visible))
	b.WriteString(" (external: ")
	b.WriteString(strconv.Itoa(externalVisible))
	b.WriteString(") · **Unique actors:** ")
	b.WriteString(strconv.Itoa(metrics.UniqueActors.Size()))
	b.WriteString(" · **Visitor actions:** ")
	b.WriteString(strconv.Itoa(gbSigns + tipCount + pollVotes + rsvpCount))
	b.WriteString(" · **3rd-party widgets:** ")
	b.WriteString(strconv.Itoa(len(metrics.ImportsKnown)))
	b.WriteString("\n\n")

	b.WriteString("**Browse:** ")
	b.WriteString(renderDirNav("_landing_"))
	b.WriteString("\n\n")

	b.WriteString("## Latest pages\n\n")
	shown := 0
	for i := len(pageOrder) - 1; i >= 0 && shown < 10; i-- {
		p := getPage(pageOrder[i])
		if p == nil || p.Hidden {
			continue
		}
		shown++
		displayTitle := p.Handle
		if p.Title != "" {
			displayTitle = croftkit.SanitizeInline(p.Title)
		}
		b.WriteString("- ")
		b.WriteString(croftkit.ThemeIcon(p.Theme))
		b.WriteString(" [")
		b.WriteString(displayTitle)
		b.WriteString("](")
		b.WriteString(relativeRealmPath)
		b.WriteString(":")
		b.WriteString(p.Handle)
		b.WriteString(") · ")
		b.WriteString(croftkit.PageTypeLabel(p.Type))
		b.WriteString(" (`")
		b.WriteString(p.Handle)
		b.WriteString("`)\n")
	}
	if shown == 0 {
		b.WriteString("_No pages yet — be the first to claim yours!_\n")
	}
	return b.String()
}

func renderPage(handle string) string {
	page := getPage(handle)
	if page == nil || page.Hidden {
		return "# Page not found\n\nNo visible Croft page exists at " + croftkit.SanitizeCodeSpan(handle, 64) + ".\n\n[← Back to Croft](" + relativeRealmPath + ")"
	}

	var b strings.Builder
	// Optional page cover banner at top.
	if page.CoverURL != "" {
		b.WriteString("![Cover](")
		b.WriteString(page.CoverURL)
		b.WriteString(")\n\n")
	}

	// Page icon / avatar:
	// - Portfolio pages show the owner's personal PFP.
	// - Project / Community / Event / Campaign pages show an enlarged type icon
	//   unless the owner explicitly set a custom page-specific avatar.
	authorName := DisplayNameOf(page.Owner.String())
	avURL := ""
	if page.Type == "" || page.Type == croftkit.PageTypePortfolio {
		avURL = effectiveAvatar(page)
	} else if page.AvatarURL != "" {
		avURL = page.AvatarURL
	}
	// Header: bare unenclosed emoji (user-chosen or page-type default) or portfolio human avatar + title on same line.
	heading := page.Handle
	if page.Title != "" {
		heading = croftkit.SanitizeInline(page.Title)
	}
	b.WriteString("# ")
	if page.Icon != "" {
		b.WriteString(croftkit.SanitizeInline(page.Icon))
		b.WriteByte(' ')
	} else if avURL != "" {
		b.WriteString("[![Avatar](")
		b.WriteString(avURL)
		b.WriteString(")](")
		b.WriteString(relativeRealmPath)
		b.WriteString(":")
		b.WriteString(page.Handle)
		b.WriteString(") ")
	} else {
		b.WriteString(croftkit.PageTypeEmoji(page.Type))
		b.WriteByte(' ')
	}
	b.WriteString(heading)
	b.WriteString("\n\n")
	ownerShort := shortOwnerAddr(page.Owner.String())
	if page.Type != "" && page.Type != croftkit.DefaultPageType || len(page.Tags) > 0 || authorName != "" || ownerShort != "" {
		metaStarted := false
		if authorName != "" {
			b.WriteString("by **" + croftkit.SanitizeInline(authorName) + "** (`" + ownerShort + "`)")
			metaStarted = true
		} else if ownerShort != "" {
			b.WriteString("by `" + ownerShort + "`")
			metaStarted = true
		}
		if page.Type != "" && page.Type != croftkit.DefaultPageType {
			if metaStarted {
				b.WriteString(" · ")
			}
			b.WriteString(croftkit.PageTypeLabel(page.Type))
			metaStarted = true
		}
		for _, tag := range page.Tags {
			if metaStarted {
				b.WriteString(" · ")
			}
			b.WriteString("`#")
			b.WriteString(tag)
			b.WriteByte('`')
			metaStarted = true
		}
		b.WriteString("\n\n")
	}

	pagePath := realmPath + ":" + page.Handle
	goalReached := false
	for _, s := range page.Slots {
		if (s.Kind == "tipjar" || s.Kind == "donate") && tipjar.IsGoalReached(page.Owner, page.Handle, s.Cfg) {
			goalReached = true
			break
		}
	}
	renderedSlots := 0
	for _, slot := range page.Slots {
		entry := getActiveKind(slot.Kind)
		if entry == nil {
			if renderedSlots > 0 {
				b.WriteString("---\n\n")
			}
			renderedSlots++
			b.WriteString("> ⚠️ Widget unavailable (`")
			b.WriteString(croftkit.SanitizeInline(slot.Kind))
			b.WriteString("`)\n\n")
			continue
		}
		ctx := croftkit.RenderCtx{
			Owner:       page.Owner,
			PageID:      page.Handle,
			Handle:      page.Handle,
			PageType:    page.Type,
			Cfg:         slot.Cfg,
			Theme:       page.Theme,
			ButtonStyle: page.ButtonStyle,
			Accent:      page.Accent,
			LinkColor:   page.LinkColor,
			CardStyle:    page.CardStyle,
			WidgetEmojis: page.WidgetEmojis,
			GoalReached: goalReached,
			AvatarURL:   avURL,
			AuthorName: authorName,
			LookupProfile: func(a address) (string, string) {
				return DisplayNameOf(a.String()), AvatarOf(a.String())
			},
			PagePath:    pagePath,
		}
		raw := safeRenderWidget(entry.W, ctx, slot.Kind)
		out := croftkit.SanitizeForTier(raw, entry.Tier, entry.Source)
		if out != "" {
			if renderedSlots > 0 {
				b.WriteString("---\n\n")
			}
			renderedSlots++
			b.WriteString(out)
			if !strings.HasSuffix(out, "\n") {
				b.WriteByte('\n')
			}
			b.WriteByte('\n')
		}
	}

	if renderedSlots == 0 {
		b.WriteString("> [!TIP]\n> **This page is blank.** Click **Add widgets to this page** below to add a bio, links, hero, updates, poll, RSVP, guestbook, or donate widget directly to this page.\n\n")
		b.WriteString(gnoButton(relativeRealmPath+":edit:"+page.Handle, "Add widgets to this page", croftkit.AccentButtonVariant(page.ButtonStyle, page.Accent)))
		b.WriteString("\n\n")
	}

	// Footer (Blueprint §6.3)
	b.WriteString("---\n")
	b.WriteString("Built with Croft · [view source](")
	b.WriteString(relativeRealmPath)
	b.WriteString("$source) · [Croftfile](")
	b.WriteString(relativeRealmPath)
	b.WriteString(":source:")
	b.WriteString(page.Handle)
	b.WriteString(") · [Edit page](" + studioURL + "?edit=" + page.Handle + ") · [Make yours](" + studioURL + ")\n")
	return b.String()
}

func renderSource(handle string) string {
	src := Croftfile(handle)
	if src == "" {
		return "# Croftfile not found\n\nNo visible Croft page exists at " + croftkit.SanitizeCodeSpan(handle, 64) + "."
	}

	var b strings.Builder
	page := getPage(handle)
	b.WriteString("# Croftfile: ")
	b.WriteString(croftkit.SanitizeInline(handle))
	b.WriteString("\n\n")
	if page != nil {
		b.WriteString("_Owner: `" + page.Owner.String() + "` · Created at block #" + strconv.FormatInt(page.Created, 10) + "_\n\n")
	}
	b.WriteString(sanitize.LanguageCodeBlock("text", src))
	b.WriteString("\n\n")

	// Strip beneficiary= directives from forked tipjar/donate slots so forkers never inherit
	// the original author's payout address, then replace '+' with '%20' for gnoweb.
	forkSrc := stripBeneficiaryFromCroftfile(src)
	forkURL := strings.ReplaceAll(txlink.NewLink("ApplyCroftfile").AddArgs("src", forkSrc).URL(), "+", "%20")
	b.WriteString(gnoButton(studioURL+"?fork="+handle, "🚀 Fork in Croft Studio", "success"))
	b.WriteByte(' ')
	b.WriteString(`<gno-button href="`)
	b.WriteString(forkURL)
	b.WriteString(`" label="Fork this page" variant="outline" /> `)
	b.WriteString("[← View page](")
	b.WriteString(relativeRealmPath)
	b.WriteString(":")
	b.WriteString(handle)
	b.WriteString(")\n")
	return b.String()
}

func countVisiblePages() int {
	n := 0
	for _, h := range pageOrder {
		p := getPage(h)
		if p != nil && !p.Hidden {
			n++
		}
	}
	return n
}

func shortOwnerAddr(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:6] + "…" + addr[len(addr)-4:]
}

// stripBeneficiaryFromCroftfile removes beneficiary=... directives from tipjar
// and donate widget lines so on-chain forks never redirect funds to the original author.
func stripBeneficiaryFromCroftfile(src string) string {
	lines := strings.Split(src, "\n")
	for i, line := range lines {
		trimmed := strings.TrimSpace(line)
		lower := strings.ToLower(trimmed)
		if !strings.HasPrefix(lower, "widget:") {
			continue
		}
		rest := strings.TrimSpace(trimmed[len("widget:"):])
		pipe := strings.IndexByte(rest, '|')
		if pipe < 0 {
			continue
		}
		kind := strings.ToLower(strings.TrimSpace(rest[:pipe]))
		if kind != "tipjar" && kind != "donate" {
			continue
		}
		cfg := strings.TrimSpace(rest[pipe+1:])
		var kept []string
		for _, part := range strings.Split(cfg, ";") {
			p := strings.TrimSpace(part)
			if p == "" || strings.HasPrefix(strings.ToLower(p), "beneficiary=") {
				continue
			}
			kept = append(kept, p)
		}
		if len(kept) == 0 {
			lines[i] = "widget: " + kind
		} else {
			lines[i] = "widget: " + kind + " | " + strings.Join(kept, " ; ")
		}
	}
	return strings.Join(lines, "\n")
}

func safeRenderWidget(w croftkit.Widget, ctx croftkit.RenderCtx, kind string) (out string) {
	fallback := "> ⚠️ Widget failed to render (`" + croftkit.SanitizeInline(kind) + "`)"
	defer func() {
		if recover() != nil {
			out = fallback
		}
	}()
	if ex := revive(func() { out = w.Render(ctx) }); ex != nil {
		return fallback
	}
	return out
}
