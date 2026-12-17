package loreweave

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	lw "gno.land/p/nym-loreweave001/loreweave"
)

const (
	realmBase = "/r/nym-loreweave001/loreweave"
	pageSize  = 15
)

// Render is the gnoweb Markdown & machine-readable entrypoint for Loreweave.
func Render(path string) string {
	cleanPath, query := splitPathAndQuery(path)
	page := parsePageParam(query)

	if cleanPath == "" {
		return renderHome(page)
	}

	parts := strings.Split(cleanPath, "/")
	switch parts[0] {
	case "world":
		if len(parts) == 2 && parts[1] != "" {
			return renderWorld(parts[1], page)
		}
		if len(parts) == 3 && parts[1] != "" && parts[2] == "json" {
			return graph.ExportWorldJSON(parts[1])
		}
		return renderNotFound(path)

	case "entity":
		if len(parts) == 2 && parts[1] != "" {
			return renderEntity(parts[1])
		}
		return renderNotFound(path)

	case "type":
		if len(parts) >= 2 && parts[1] != "" {
			return renderByType(parseQueryParam(query, "world"), parts[1], page)
		}
		return renderNotFound(path)

	case "tag":
		if len(parts) >= 2 && parts[1] != "" {
			return renderByTag(parts[1], page)
		}
		return renderNotFound(path)

	case "timeline":
		return renderTimeline(parseQueryParam(query, "world"), page)

	case "canon":
		return renderCanon(parseQueryParam(query, "world"), page)

	case "leaderboard":
		return renderLeaderboard()

	case "create":
		return renderCreate()

	case "json":
		return graph.ExportJSON()

	case "context":
		if len(parts) == 2 && parts[1] != "" {
			return graph.FormatAIContext(parts[1])
		}
		return renderNotFound(path)

	case "export":
		return graph.ExportMarkdownCanon(parseQueryParam(query, "world"))

	case "search":
		return renderSearch(parseQueryParam(query, "q"), page)

	default:
		return renderNotFound(path)
	}
}

func splitPathAndQuery(path string) (string, string) {
	path = strings.TrimSpace(path)
	var query string
	if idx := strings.Index(path, "?"); idx >= 0 {
		query = path[idx+1:]
		path = path[:idx]
	}
	path = strings.Trim(path, "/")
	return path, query
}

func parseQueryParam(query, key string) string {
	if query == "" || key == "" {
		return ""
	}
	pairs := strings.Split(query, "&")
	for _, p := range pairs {
		if idx := strings.Index(p, "="); idx >= 0 {
			if p[:idx] == key {
				val := strings.ReplaceAll(p[idx+1:], "+", " ")
				val = strings.ReplaceAll(val, "%20", " ")
				return strings.TrimSpace(val)
			}
		}
	}
	return ""
}

func parsePageParam(query string) int {
	raw := parseQueryParam(query, "page")
	if raw == "" {
		return 1
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1 {
		return 1
	}
	return n
}

func routeLink(route string) string {
	if route == "" {
		return realmBase
	}
	return realmBase + ":" + route
}

func renderNav() string {
	var b strings.Builder
	b.WriteString("**Loreweave** — ")
	b.WriteString("[Home](" + routeLink("") + ") | ")
	b.WriteString("[Canon](" + routeLink("canon") + ") | ")
	b.WriteString("[Timeline](" + routeLink("timeline") + ") | ")
	b.WriteString("[Leaderboard](" + routeLink("leaderboard") + ") | ")
	b.WriteString("[Create](" + routeLink("create") + ") | ")
	b.WriteString("[JSON](" + routeLink("json") + ") | ")
	b.WriteString("[Export](" + routeLink("export") + ")\n\n---\n\n")
	return b.String()
}

func renderTypeFilterBar(worldID string) string {
	var b strings.Builder
	b.WriteString("**Filter by Type:** ")
	types := lw.AllEntityTypes()
	for i, t := range types {
		if i > 0 {
			b.WriteString(" · ")
		}
		if worldID != "" {
			b.WriteString("[" + lw.TypeBadge(t) + "](" + routeLink("type/"+t+"?world="+worldID) + ")")
		} else {
			b.WriteString("[" + lw.TypeBadge(t) + "](" + routeLink("type/"+t) + ")")
		}
	}
	b.WriteString("\n\n")
	return b.String()
}

func renderEntityTable(entities []lw.Entity) string {
	if len(entities) == 0 {
		return "_No entities found._\n"
	}
	var b strings.Builder
	b.WriteString("| Entity | Type | World | Status | Score |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :---: |\n")
	for _, e := range entities {
		b.WriteString("| [**" + lw.EscapeMD(e.Name) + "**](" + routeLink("entity/"+e.ID) + ") ")
		b.WriteString("| [" + lw.TypeBadge(e.Type) + "](" + routeLink("type/"+e.Type) + ") ")
		b.WriteString("| [" + lw.EscapeMD(e.WorldID) + "](" + routeLink("world/"+e.WorldID) + ") ")
		b.WriteString("| " + lw.CanonBadge(e.IsCanon) + " ")
		b.WriteString("| **" + strconv.Itoa(e.Score) + "** (+" + strconv.Itoa(e.Upvotes) + "/-" + strconv.Itoa(e.Downvotes) + ") |\n")
	}
	return b.String()
}

func renderHome(page int) string {
	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# Loreweave — On-Chain Collaborative Knowledge Graph\n\n")
	b.WriteString("Create shared worlds, link characters, places, and events, and vote lore into **immutable on-chain Canon** that other Gno realms, games, and AI agents can import as living truth.\n\n")

	// Global stats & quick actions
	b.WriteString("**Worlds:** `" + strconv.Itoa(graph.WorldCount()) + "` · ")
	b.WriteString("**Entities:** `" + strconv.Itoa(graph.EntityCount()) + "` · ")
	b.WriteString("**Relations:** `" + strconv.Itoa(graph.RelationCount()) + "`\n\n")

	createWorldURL := txlink.NewLink("CreateWorld").
		AddArgs("id", "my-world", "name", "My World", "desc", "Describe your world...", "quorum", "3", "approvalPct", "66").
		URL()
	createEntityURL := txlink.NewLink("CreateEntity").
		AddArgs("worldID", "aetheria", "entityType", "character", "name", "New Hero", "desc", "Backstory...", "tagsCSV", "hero").
		URL()
	b.WriteString("[+ Create World](" + createWorldURL + ") · ")
	b.WriteString("[+ Create Entity](" + createEntityURL + ") · ")
	b.WriteString("[Full Creation Guide](" + routeLink("create") + ")\n\n")

	// Featured Worlds
	b.WriteString("## Worlds\n\n")
	worlds := graph.ListWorlds()
	if len(worlds) == 0 {
		b.WriteString("_No worlds created yet. Click **+ Create World** above to launch the first universe!_\n\n")
	} else {
		b.WriteString("| World | Description | Entities | Relations | Canon | Quorum |\n")
		b.WriteString("| :--- | :--- | :---: | :---: | :---: | :---: |\n")
		for _, w := range worlds {
			b.WriteString("| [**" + lw.EscapeMD(w.Name) + "**](" + routeLink("world/"+w.ID) + ") ")
			b.WriteString("| " + lw.EscapeMD(w.Description) + " ")
			b.WriteString("| " + strconv.Itoa(w.EntityCount) + " ")
			b.WriteString("| " + strconv.Itoa(w.RelationCount) + " ")
			b.WriteString("| **" + strconv.Itoa(w.CanonCount) + "** ")
			b.WriteString("| " + strconv.Itoa(w.CanonQuorum) + " @ " + strconv.Itoa(w.CanonApprovalPct) + "% |\n")
		}
		b.WriteByte('\n')
	}

	b.WriteString(renderTypeFilterBar(""))

	// Top Canon Entities
	topCanon, canonTotal := graph.ListCanon("", 1, 5)
	b.WriteString("## Top Canon Entities (" + strconv.Itoa(canonTotal) + ")\n\n")
	b.WriteString(renderEntityTable(topCanon))
	if canonTotal > 5 {
		b.WriteString("\n[View all Canon entities →](" + routeLink("canon") + ")\n")
	}
	b.WriteByte('\n')

	// Latest Entities (paginated)
	latest, total := graph.ListLatestEntities(page, pageSize)
	b.WriteString("## Latest Lore Entities (" + strconv.Itoa(total) + ")\n\n")
	b.WriteString(renderEntityTable(latest))
	b.WriteString(lw.FormatPagination(routeLink(""), page, pageSize, total))

	return b.String()
}

func renderWorld(worldID string, page int) string {
	w, ok := graph.GetWorld(worldID)
	if !ok {
		return renderNotFound("world/" + worldID)
	}

	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# World: " + lw.EscapeMD(w.Name) + " (`" + w.ID + "`)\n\n")
	if w.Description != "" {
		b.WriteString(lw.EscapeMDBlock(w.Description) + "\n\n")
	}

	b.WriteString("**Entities:** `" + strconv.Itoa(w.EntityCount) + "` · ")
	b.WriteString("**Relations:** `" + strconv.Itoa(w.RelationCount) + "` · ")
	b.WriteString("**Canon:** `" + strconv.Itoa(w.CanonCount) + "` · ")
	b.WriteString("**Canon Rule:** `" + strconv.Itoa(w.CanonQuorum) + " votes @ " + strconv.Itoa(w.CanonApprovalPct) + "% approval`\n\n")

	addEntityURL := txlink.NewLink("CreateEntity").
		AddArgs("worldID", w.ID, "entityType", "character", "name", "", "desc", "", "tagsCSV", "").
		URL()
	b.WriteString("[+ Add Entity to " + lw.EscapeMD(w.Name) + "](" + addEntityURL + ") · ")
	b.WriteString("[World Canon](" + routeLink("canon?world="+w.ID) + ") · ")
	b.WriteString("[World Timeline](" + routeLink("timeline?world="+w.ID) + ") · ")
	b.WriteString("[World JSON](" + routeLink("world/"+w.ID+"/json") + ") · ")
	b.WriteString("[Export Markdown](" + routeLink("export?world="+w.ID) + ")\n\n")

	b.WriteString(renderTypeFilterBar(w.ID))

	// Canon in this World
	canonEnts, canonTotal := graph.ListCanon(w.ID, 1, 8)
	b.WriteString("## Canon Lore (" + strconv.Itoa(canonTotal) + ")\n\n")
	b.WriteString(renderEntityTable(canonEnts))
	b.WriteByte('\n')

	// All Entities in this World
	ents, total := graph.ListEntitiesByWorld(w.ID, page, pageSize)
	b.WriteString("## All Entities in " + lw.EscapeMD(w.Name) + " (" + strconv.Itoa(total) + ")\n\n")
	b.WriteString(renderEntityTable(ents))
	b.WriteString(lw.FormatPagination(routeLink("world/"+w.ID), page, pageSize, total))

	return b.String()
}

func renderEntity(entityID string) string {
	e, ok := graph.GetEntity(entityID)
	if !ok {
		return renderNotFound("entity/" + entityID)
	}
	w, _ := graph.GetWorld(e.WorldID)

	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("[← Back to " + lw.EscapeMD(w.Name) + "](" + routeLink("world/"+e.WorldID) + ")\n\n")
	b.WriteString("# " + lw.EscapeMD(e.Name) + " " + lw.TypeBadge(e.Type) + " " + lw.CanonBadge(e.IsCanon) + "\n\n")

	b.WriteString("**ID:** `" + e.ID + "` · ")
	b.WriteString("**World:** [" + lw.EscapeMD(w.Name) + "](" + routeLink("world/"+e.WorldID) + ") · ")
	b.WriteString("**Score:** **" + strconv.Itoa(e.Score) + "** (`+" + strconv.Itoa(e.Upvotes) + "` / `-" + strconv.Itoa(e.Downvotes) + "`) · ")
	b.WriteString("**Creator:** `" + e.Creator.String() + "`\n\n")

	// Action bar (1-click Adena txlink buttons)
	upURL := txlink.NewLink("VoteEntity").AddArgs("entityID", e.ID, "vote", "1").URL()
	downURL := txlink.NewLink("VoteEntity").AddArgs("entityID", e.ID, "vote", "-1").URL()
	retractURL := txlink.NewLink("VoteEntity").AddArgs("entityID", e.ID, "vote", "0").URL()
	linkURL := txlink.NewLink("CreateRelation").AddArgs("fromID", e.ID, "toID", "", "relType", "allied_with", "desc", "").URL()

	b.WriteString("[▲ Upvote (+1)](" + upURL + ") · ")
	b.WriteString("[▼ Downvote (-1)](" + downURL + ") · ")
	b.WriteString("[↺ Retract Vote](" + retractURL + ") · ")
	b.WriteString("[🔗 Add Relation](" + linkURL + ") · ")
	b.WriteString("[🤖 AI / gnomcp Context](" + routeLink("context/"+e.ID) + ")")
	if !e.IsCanon {
		editURL := txlink.NewLink("UpdateEntity").AddArgs("entityID", e.ID, "name", e.Name, "desc", e.Description, "tagsCSV", strings.Join(e.Tags, ",")).URL()
		b.WriteString(" · [✎ Edit Draft](" + editURL + ")")
	}
	b.WriteString("\n\n")

	if e.IsCanon {
		b.WriteString("> **Canon Immutability Active:** This entity has reached community consensus and is permanently locked against in-place edits.\n\n")
	}

	b.WriteString("## Lore Description\n\n")
	b.WriteString(lw.EscapeMDBlock(e.Description) + "\n\n")

	// Clickable Tag Chips
	if len(e.Tags) > 0 {
		b.WriteString("**Tags:** ")
		for i, tag := range e.Tags {
			if i > 0 {
				b.WriteString(" · ")
			}
			b.WriteString("[`#" + tag + "`](" + routeLink("tag/"+tag) + ")")
		}
		b.WriteString("\n\n")
	}

	// Inline ASCII 1-hop relationship tree
	b.WriteString("## Local Knowledge Graph (1-Hop)\n\n")
	b.WriteString(graph.RenderASCIIGraph(e.ID))
	b.WriteByte('\n')

	// Outgoing Relations
	outRels := graph.GetOutgoingRelations(e.ID)
	b.WriteString("## Outgoing Relations (" + strconv.Itoa(len(outRels)) + ")\n\n")
	if len(outRels) == 0 {
		b.WriteString("_No outgoing relations yet._\n\n")
	} else {
		b.WriteString("| Relation | Target | Description | Status | Score | Vote |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :---: | :---: |\n")
		for _, r := range outRels {
			dstName := r.ToID
			if dst, ok := graph.GetEntity(r.ToID); ok {
				dstName = lw.EscapeMD(dst.Name)
			}
			rUp := txlink.NewLink("VoteRelation").AddArgs("relID", r.ID, "vote", "1").URL()
			rDown := txlink.NewLink("VoteRelation").AddArgs("relID", r.ID, "vote", "-1").URL()
			b.WriteString("| `" + r.RelationType + "` ")
			b.WriteString("| [**" + dstName + "**](" + routeLink("entity/"+r.ToID) + ") ")
			b.WriteString("| " + lw.EscapeMD(r.Description) + " ")
			b.WriteString("| " + lw.CanonBadge(r.IsCanon) + " ")
			b.WriteString("| " + strconv.Itoa(r.Score) + " ")
			b.WriteString("| [▲](" + rUp + ") [▼](" + rDown + ") |\n")
		}
		b.WriteByte('\n')
	}

	// Incoming Relations
	inRels := graph.GetIncomingRelations(e.ID)
	b.WriteString("## Incoming Relations (" + strconv.Itoa(len(inRels)) + ")\n\n")
	if len(inRels) == 0 {
		b.WriteString("_No incoming relations yet._\n\n")
	} else {
		b.WriteString("| Source | Relation | Description | Status | Score | Vote |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :---: | :---: |\n")
		for _, r := range inRels {
			srcName := r.FromID
			if src, ok := graph.GetEntity(r.FromID); ok {
				srcName = lw.EscapeMD(src.Name)
			}
			rUp := txlink.NewLink("VoteRelation").AddArgs("relID", r.ID, "vote", "1").URL()
			rDown := txlink.NewLink("VoteRelation").AddArgs("relID", r.ID, "vote", "-1").URL()
			b.WriteString("| [**" + srcName + "**](" + routeLink("entity/"+r.FromID) + ") ")
			b.WriteString("| `" + r.RelationType + "` ")
			b.WriteString("| " + lw.EscapeMD(r.Description) + " ")
			b.WriteString("| " + lw.CanonBadge(r.IsCanon) + " ")
			b.WriteString("| " + strconv.Itoa(r.Score) + " ")
			b.WriteString("| [▲](" + rUp + ") [▼](" + rDown + ") |\n")
		}
		b.WriteByte('\n')
	}

	return b.String()
}

func renderWorldFilterBar(route string, activeWorld string) string {
	worlds := graph.ListWorlds()
	if len(worlds) == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("**Filter by World:** ")
	if activeWorld == "" {
		b.WriteString("**All Worlds**")
	} else {
		b.WriteString("[All Worlds](" + routeLink(route) + ")")
	}
	for _, w := range worlds {
		b.WriteString(" · ")
		if activeWorld == w.ID {
			b.WriteString("**" + lw.EscapeMD(w.Name) + "**")
		} else {
			b.WriteString("[" + lw.EscapeMD(w.Name) + "](" + routeLink(route+"?world="+w.ID) + ")")
		}
	}
	b.WriteString("\n\n")
	return b.String()
}

func renderByType(worldID, entityType string, page int) string {
	normType := strings.ToLower(strings.TrimSpace(entityType))
	var b strings.Builder
	b.WriteString(renderNav())

	if !lw.IsValidEntityType(normType) {
		b.WriteString("# Unknown Entity Type: `" + lw.EscapeMD(entityType) + "`\n\n")
		b.WriteString("Valid types are:\n\n")
		b.WriteString(renderTypeFilterBar(""))
		return b.String()
	}

	normWorld := lw.NormalizeSlug(worldID)
	if normWorld != "" {
		b.WriteString("# Type: " + lw.TypeBadge(normType) + " in `" + normWorld + "`\n\n")
	} else {
		b.WriteString("# Type: " + lw.TypeBadge(normType) + "\n\n")
	}
	b.WriteString(renderWorldFilterBar("type/"+normType, normWorld))
	b.WriteString(renderTypeFilterBar(normWorld))

	ents, total := graph.ListByType(normWorld, normType, page, pageSize)
	b.WriteString(renderEntityTable(ents))

	base := routeLink("type/" + normType)
	if normWorld != "" {
		base = routeLink("type/" + normType + "?world=" + normWorld)
	}
	b.WriteString(lw.FormatPagination(base, page, pageSize, total))
	return b.String()
}

func renderByTag(tag string, page int) string {
	normTag := lw.NormalizeTag(tag)
	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# Tag: `#" + lw.EscapeMD(normTag) + "`\n\n")
	if normTag == "" {
		b.WriteString("_Invalid or empty tag._ [Return Home](" + routeLink("") + ")\n")
		return b.String()
	}

	ents, total := graph.ListByTag(normTag, page, pageSize)
	if total == 0 {
		b.WriteString("_No entities tagged `#" + normTag + "` yet._\n\n")
		b.WriteString("[← Back to Home](" + routeLink("") + ")\n")
		return b.String()
	}
	b.WriteString("Found **" + strconv.Itoa(total) + "** entities tagged `#" + normTag + "`:\n\n")
	b.WriteString(renderEntityTable(ents))
	b.WriteString(lw.FormatPagination(routeLink("tag/"+normTag), page, pageSize, total))
	return b.String()
}

func renderTimeline(worldID string, page int) string {
	normWorld := lw.NormalizeSlug(worldID)
	var b strings.Builder
	b.WriteString(renderNav())
	if normWorld != "" {
		b.WriteString("# Lore Timeline — `" + normWorld + "`\n\n")
	} else {
		b.WriteString("# Lore Timeline (Chronological Events)\n\n")
	}
	b.WriteString(renderWorldFilterBar("timeline", normWorld))

	events, total := graph.ListTimeline(normWorld, page, pageSize)
	if total == 0 {
		addEventURL := txlink.NewLink("CreateEntity").
			AddArgs("worldID", "aetheria", "entityType", "event", "name", "", "desc", "", "tagsCSV", "history").
			URL()
		b.WriteString("_No timeline events recorded yet._ [+ Add First Event](" + addEventURL + ")\n")
		return b.String()
	}

	for _, ev := range events {
		b.WriteString("### [" + lw.EscapeMD(ev.Name) + "](" + routeLink("entity/"+ev.ID) + ") " + lw.CanonBadge(ev.IsCanon) + "\n")
		b.WriteString("**World:** [" + lw.EscapeMD(ev.WorldID) + "](" + routeLink("world/"+ev.WorldID) + ") · ")
		b.WriteString("**ID:** `" + ev.ID + "` · **Score:** " + strconv.Itoa(ev.Score) + "\n\n")
		b.WriteString(lw.EscapeMDBlock(ev.Description) + "\n")

		rels := graph.GetRelations(ev.ID)
		if len(rels) > 0 {
			b.WriteString("\n_Connected Lore:_ ")
			for i, r := range rels {
				if i > 0 {
					b.WriteString(" · ")
				}
				otherID := r.ToID
				if otherID == ev.ID {
					otherID = r.FromID
				}
				otherName := otherID
				if other, ok := graph.GetEntity(otherID); ok {
					otherName = lw.EscapeMD(other.Name)
				}
				b.WriteString("[" + otherName + "](" + routeLink("entity/"+otherID) + ") (`" + r.RelationType + "`)")
			}
			b.WriteByte('\n')
		}
		b.WriteString("\n---\n\n")
	}

	base := routeLink("timeline")
	if normWorld != "" {
		base = routeLink("timeline?world=" + normWorld)
	}
	b.WriteString(lw.FormatPagination(base, page, pageSize, total))
	return b.String()
}

func renderCanon(worldID string, page int) string {
	normWorld := lw.NormalizeSlug(worldID)
	var b strings.Builder
	b.WriteString(renderNav())
	if normWorld != "" {
		b.WriteString("# Official Canon Registry — `" + normWorld + "`\n\n")
	} else {
		b.WriteString("# Official Canon Registry\n\n")
	}
	b.WriteString("Entities listed here met community quorum and approval thresholds and are **permanently locked** against in-place edits.\n\n")
	b.WriteString(renderWorldFilterBar("canon", normWorld))

	ents, total := graph.ListCanon(normWorld, page, pageSize)
	b.WriteString(renderEntityTable(ents))

	base := routeLink("canon")
	if normWorld != "" {
		base = routeLink("canon?world=" + normWorld)
	}
	b.WriteString(lw.FormatPagination(base, page, pageSize, total))
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# Proof-of-Lore Leaderboard\n\n")
	b.WriteString("On-chain contribution rankings rewarding community worldbuilders.\n\n")
	b.WriteString("**Scoring Formula:** `Entity Created (+5)` · `Relation Linked (+3)` · `Promoted to Canon (+15)` · `First Vote on Target (+1, anti-farming)`\n\n")

	lb := graph.GetLeaderboard(50)
	if len(lb) == 0 {
		b.WriteString("_No contributors yet. Create an entity or cast a vote to claim #1!_\n")
		return b.String()
	}
	b.WriteString("| Rank | Contributor | Lore Score | Canon Hits | Entities | Relations | Votes |\n")
	b.WriteString("| :---: | :--- | :---: | :---: | :---: | :---: | :---: |\n")
	for i, s := range lb {
		b.WriteString("| **#" + strconv.Itoa(i+1) + "** ")
		b.WriteString("| `" + s.Address.String() + "` ")
		b.WriteString("| **" + strconv.Itoa(s.LoreScore) + "** ")
		b.WriteString("| " + strconv.Itoa(s.CanonCount) + " ")
		b.WriteString("| " + strconv.Itoa(s.EntitiesCreated) + " ")
		b.WriteString("| " + strconv.Itoa(s.RelationsAdded) + " ")
		b.WriteString("| " + strconv.Itoa(s.VotesCast) + " |\n")
	}
	return b.String()
}

func renderCreate() string {
	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# Create & Contribute to Loreweave\n\n")
	b.WriteString("Contribute in 1 click using **Adena Wallet (`txlink`)** or via the **`gnokey` CLI**.\n\n")

	wURL := txlink.NewLink("CreateWorld").AddArgs("id", "my-world", "name", "My World", "desc", "A new lore universe.", "quorum", "3", "approvalPct", "66").URL()
	eURL := txlink.NewLink("CreateEntity").AddArgs("worldID", "aetheria", "entityType", "character", "name", "Aria", "desc", "A skilled ranger.", "tagsCSV", "ranger,hero").URL()
	rURL := txlink.NewLink("CreateRelation").AddArgs("fromID", "ent_000001", "toID", "ent_000002", "relType", "lives_in", "desc", "Connection details.").URL()
	vURL := txlink.NewLink("VoteEntity").AddArgs("entityID", "ent_000001", "vote", "1").URL()

	b.WriteString("## 1-Click Adena Wallet Actions\n\n")
	b.WriteString("1. [**Create a New World**](" + wURL + ") — Launch an isolated lore universe with custom Canon quorum.\n")
	b.WriteString("2. [**Create an Entity**](" + eURL + ") — Add a `character`, `place`, `event`, `item`, `concept`, or `faction`.\n")
	b.WriteString("3. [**Create a Relation**](" + rURL + ") — Connect two entities within the same world.\n")
	b.WriteString("4. [**Vote into Canon (+1 / -1 / 0)**](" + vURL + ") — Once quorum & approval are met, Canon locks permanently.\n\n")

	b.WriteString("## CLI Templates (`gnokey`)\n\n")
	b.WriteString("```bash\n")
	b.WriteString("# Create an Entity\n")
	b.WriteString("gnokey maketx call \\\n")
	b.WriteString("  -pkgpath \"gno.land/r/nym-loreweave001/loreweave\" \\\n")
	b.WriteString("  -func \"CreateEntity\" \\\n")
	b.WriteString("  -args \"aetheria\" -args \"character\" -args \"Aria\" \\\n")
	b.WriteString("  -args \"A skilled sky ranger.\" -args \"ranger,hero\" \\\n")
	b.WriteString("  -gas-fee 100000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -broadcast -chainid \"gnoland-1\" \\\n")
	b.WriteString("  -remote \"https://rpc.gno.land:443\" <YOUR_KEY>\n\n")
	b.WriteString("# Link Two Entities\n")
	b.WriteString("gnokey maketx call \\\n")
	b.WriteString("  -pkgpath \"gno.land/r/nym-loreweave001/loreweave\" \\\n")
	b.WriteString("  -func \"CreateRelation\" \\\n")
	b.WriteString("  -args \"ent_000001\" -args \"ent_000002\" \\\n")
	b.WriteString("  -args \"lives_in\" -args \"Dwells in the Whispering Woods\" \\\n")
	b.WriteString("  -gas-fee 100000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -broadcast -chainid \"gnoland-1\" \\\n")
	b.WriteString("  -remote \"https://rpc.gno.land:443\" <YOUR_KEY>\n\n")
	b.WriteString("# Vote Entity (+1 upvote, -1 downvote, 0 retract)\n")
	b.WriteString("gnokey maketx call \\\n")
	b.WriteString("  -pkgpath \"gno.land/r/nym-loreweave001/loreweave\" \\\n")
	b.WriteString("  -func \"VoteEntity\" -args \"ent_000001\" -args \"1\" \\\n")
	b.WriteString("  -gas-fee 100000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -broadcast -chainid \"gnoland-1\" \\\n")
	b.WriteString("  -remote \"https://rpc.gno.land:443\" <YOUR_KEY>\n")
	b.WriteString("```\n")
	return b.String()
}

func encodeQueryValue(s string) string {
	s = strings.TrimSpace(s)
	s = strings.ReplaceAll(s, "%", "%25")
	s = strings.ReplaceAll(s, " ", "%20")
	s = strings.ReplaceAll(s, "&", "%26")
	s = strings.ReplaceAll(s, "#", "%23")
	s = strings.ReplaceAll(s, "(", "%28")
	s = strings.ReplaceAll(s, ")", "%29")
	s = strings.ReplaceAll(s, "[", "%5B")
	s = strings.ReplaceAll(s, "]", "%5D")
	return s
}

func renderSearch(query string, page int) string {
	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# Search Lore\n\n")
	if strings.TrimSpace(query) == "" {
		b.WriteString("Use direct URL queries like [`search?q=aria`](" + routeLink("search?q=aria") + ") to search entity names, descriptions, and tags, or browse by type below:\n\n")
		b.WriteString(renderTypeFilterBar(""))
		return b.String()
	}
	ents, total := graph.SearchEntities(query, page, pageSize)
	b.WriteString("Found **" + strconv.Itoa(total) + "** results for **`" + lw.EscapeMD(query) + "`**:\n\n")
	b.WriteString(renderEntityTable(ents))
	b.WriteString(lw.FormatPagination(routeLink("search?q="+encodeQueryValue(query)), page, pageSize, total))
	return b.String()
}

func renderNotFound(path string) string {
	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# Page Not Found\n\n")
	b.WriteString("No Loreweave route matched `" + lw.EscapeMD(path) + "`.\n\n")
	b.WriteString("[Return to Loreweave Home](" + routeLink("") + ")\n")
	return b.String()
}
