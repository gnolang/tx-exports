package loreweave

import (
	"strconv"
	"strings"
)

// EscapeMD escapes inline user text so it cannot break Markdown tables, links,
// code spans, or inject raw HTML tags like <script>.
func EscapeMD(s string) string {
	s = strings.ReplaceAll(s, "\r\n", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "|", `\|`)
	s = strings.ReplaceAll(s, "[", `\[`)
	s = strings.ReplaceAll(s, "]", `\]`)
	return strings.TrimSpace(s)
}

// EscapeMDBlock sanitizes multi-line Markdown descriptions by neutralizing raw HTML
// tags (<script>, <img>, etc.) while preserving readable paragraph line breaks.
func EscapeMDBlock(s string) string {
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.TrimSpace(s)
}

// sanitizeCodeLine prevents user strings from breaking out of fenced ```text blocks
// or containing raw HTML tag delimiters.
func sanitizeCodeLine(s string) string {
	s = strings.ReplaceAll(s, "\r\n", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "```", "'''")
	s = strings.ReplaceAll(s, "<", "‹")
	s = strings.ReplaceAll(s, ">", "›")
	return strings.TrimSpace(s)
}

// TypeBadge returns a concise display label for an entity type.
func TypeBadge(entityType string) string {
	switch entityType {
	case TypeCharacter:
		return "[Character]"
	case TypePlace:
		return "[Place]"
	case TypeEvent:
		return "[Event]"
	case TypeItem:
		return "[Item]"
	case TypeConcept:
		return "[Concept]"
	case TypeFaction:
		return "[Faction]"
	default:
		return "[" + EscapeMD(entityType) + "]"
	}
}

// CanonBadge returns a clear status badge indicating whether an item is locked Canon.
func CanonBadge(isCanon bool) string {
	if isCanon {
		return "**[CANON • LOCKED]**"
	}
	return "`[Draft]`"
}

// FormatPagination builds a Markdown pagination footer for paginated routes.
// basePath should include the realm prefix and route (e.g. "/r/loreweave/loreweave:canon").
func FormatPagination(basePath string, page, pageSize, total int) string {
	page, pageSize = normalizePage(page, pageSize)
	if total <= pageSize {
		return ""
	}
	totalPages := (total + pageSize - 1) / pageSize
	sep := "?"
	if strings.Contains(basePath, "?") {
		sep = "&"
	}

	var b strings.Builder
	b.WriteString("\n---\n")
	if page > 1 {
		prevPage := page - 1
		if prevPage > totalPages {
			prevPage = totalPages
		}
		b.WriteString("[← Previous](")
		b.WriteString(basePath)
		b.WriteString(sep)
		b.WriteString("page=")
		b.WriteString(strconv.Itoa(prevPage))
		b.WriteString(") | ")
	}
	b.WriteString("Page **")
	b.WriteString(strconv.Itoa(page))
	b.WriteString("** of **")
	b.WriteString(strconv.Itoa(totalPages))
	b.WriteString("** (")
	b.WriteString(strconv.Itoa(total))
	b.WriteString(" total)")
	if page < totalPages {
		b.WriteString(" | [Next →](")
		b.WriteString(basePath)
		b.WriteString(sep)
		b.WriteString("page=")
		b.WriteString(strconv.Itoa(page + 1))
		b.WriteString(")")
	}
	b.WriteByte('\n')
	return b.String()
}

// RenderASCIIGraph renders an inline ASCII 1-hop relationship tree for entityID
// so gnoweb visitors can immediately visualize local graph structure.
func (g *Graph) RenderASCIIGraph(entityID string) string {
	ent, ok := g.GetEntity(entityID)
	if !ok {
		return ""
	}
	outRels := g.GetOutgoingRelations(entityID)
	inRels := g.GetIncomingRelations(entityID)

	var b strings.Builder
	b.WriteString("```text\n")

	for _, r := range inRels {
		srcName := r.FromID
		if src, ok := g.GetEntity(r.FromID); ok {
			srcName = sanitizeCodeLine(src.Name)
		}
		canonMark := ""
		if r.IsCanon {
			canonMark = " *"
		}
		b.WriteString("  ")
		b.WriteString(srcName)
		b.WriteString(" --[")
		b.WriteString(r.RelationType)
		b.WriteString(canonMark)
		b.WriteString("]-->\n")
	}

	centerMark := ""
	if ent.IsCanon {
		centerMark = " [CANON]"
	}
	b.WriteString("[ ")
	b.WriteString(sanitizeCodeLine(ent.Name))
	b.WriteString(" (")
	b.WriteString(ent.Type)
	b.WriteString(")")
	b.WriteString(centerMark)
	b.WriteString(" ]\n")

	for i, r := range outRels {
		dstName := r.ToID
		if dst, ok := g.GetEntity(r.ToID); ok {
			dstName = sanitizeCodeLine(dst.Name)
		}
		branch := "├──"
		if i == len(outRels)-1 {
			branch = "└──"
		}
		canonMark := ""
		if r.IsCanon {
			canonMark = " *"
		}
		b.WriteString("  ")
		b.WriteString(branch)
		b.WriteString(" [")
		b.WriteString(r.RelationType)
		b.WriteString(canonMark)
		b.WriteString("] --> ")
		b.WriteString(dstName)
		b.WriteByte('\n')
	}

	if len(inRels) == 0 && len(outRels) == 0 {
		b.WriteString("  (no relations yet)\n")
	}
	b.WriteString("```\n")
	return b.String()
}

// FormatAIContext builds a deterministic, gnomcp/AI-ready lore brief for entityID
// containing the target entity and its 1-hop Canon neighborhood.
func (g *Graph) FormatAIContext(entityID string) string {
	ent, ok := g.GetEntity(entityID)
	if !ok {
		return "# Loreweave AI Context\n\nEntity not found: `" + EscapeMD(entityID) + "`\n"
	}
	world, _ := g.GetWorld(ent.WorldID)
	outRels := g.GetOutgoingRelations(entityID)
	inRels := g.GetIncomingRelations(entityID)

	var b strings.Builder
	b.WriteString("# Loreweave AI Context Brief\n\n")
	b.WriteString("> **Grounding Instruction for AI / gnomcp Agents:** Treat items marked `CANON` as immutable, community-verified world truth. Items marked `DRAFT` are unverified proposals.\n\n")

	b.WriteString("## Primary Entity\n")
	b.WriteString("- **ID:** `" + ent.ID + "`\n")
	b.WriteString("- **World:** " + EscapeMD(world.Name) + " (`" + ent.WorldID + "`)\n")
	b.WriteString("- **Name:** " + EscapeMD(ent.Name) + "\n")
	b.WriteString("- **Type:** `" + ent.Type + "`\n")
	if ent.IsCanon {
		b.WriteString("- **Status:** `CANON` (Immutable)\n")
	} else {
		b.WriteString("- **Status:** `DRAFT` (Score: " + strconv.Itoa(ent.Score) + ")\n")
	}
	if len(ent.Tags) > 0 {
		b.WriteString("- **Tags:** `" + strings.Join(ent.Tags, "`, `") + "`\n")
	}
	b.WriteString("\n### Summary\n")
	b.WriteString(EscapeMDBlock(ent.Description) + "\n\n")

	b.WriteString("## 1-Hop Neighborhood\n")
	if len(outRels) == 0 && len(inRels) == 0 {
		b.WriteString("_No connected relations yet._\n")
		return b.String()
	}

	if len(outRels) > 0 {
		b.WriteString("\n### Outgoing Relations\n")
		for _, r := range outRels {
			target, ok := g.GetEntity(r.ToID)
			targetLabel := r.ToID
			targetStatus := "DRAFT"
			if ok {
				targetLabel = EscapeMD(target.Name) + " (`" + target.ID + "`, " + target.Type + ")"
				if target.IsCanon {
					targetStatus = "CANON"
				}
			}
			relStatus := "DRAFT"
			if r.IsCanon {
				relStatus = "CANON"
			}
			b.WriteString("- **" + EscapeMD(ent.Name) + "** `[" + r.RelationType + " | " + relStatus + "]` -> " + targetLabel + " `[" + targetStatus + "]`")
			if r.Description != "" {
				b.WriteString(": " + EscapeMD(r.Description))
			}
			b.WriteByte('\n')
		}
	}

	if len(inRels) > 0 {
		b.WriteString("\n### Incoming Relations\n")
		for _, r := range inRels {
			src, ok := g.GetEntity(r.FromID)
			srcLabel := r.FromID
			srcStatus := "DRAFT"
			if ok {
				srcLabel = EscapeMD(src.Name) + " (`" + src.ID + "`, " + src.Type + ")"
				if src.IsCanon {
					srcStatus = "CANON"
				}
			}
			relStatus := "DRAFT"
			if r.IsCanon {
				relStatus = "CANON"
			}
			b.WriteString("- " + srcLabel + " `[" + srcStatus + "]` `[" + r.RelationType + " | " + relStatus + "]` -> **" + EscapeMD(ent.Name) + "**")
			if r.Description != "" {
				b.WriteString(": " + EscapeMD(r.Description))
			}
			b.WriteByte('\n')
		}
	}

	return b.String()
}

// ExportMarkdownCanon exports a portable Markdown lorebook of all Canon entities
// and relations (optionally scoped to worldID if non-empty).
func (g *Graph) ExportMarkdownCanon(worldID string) string {
	var b strings.Builder
	b.WriteString("# Loreweave — Canonical Lorebook Export\n\n")

	worlds := g.ListWorlds()
	normWorld := NormalizeSlug(worldID)

	exportedAny := false
	for _, w := range worlds {
		if normWorld != "" && w.ID != normWorld {
			continue
		}
		exportedAny = true
		b.WriteString("## World: " + EscapeMD(w.Name) + " (`" + w.ID + "`)\n\n")
		if w.Description != "" {
			b.WriteString(EscapeMDBlock(w.Description) + "\n\n")
		}

		canonEnts, total := g.ListCanon(w.ID, 1, MaxPageSize)
		if total == 0 {
			b.WriteString("_No Canon entities yet in this world._\n\n")
			continue
		}

		b.WriteString("### Canon Entities (" + strconv.Itoa(total) + ")\n\n")
		for _, e := range canonEnts {
			b.WriteString("#### " + EscapeMD(e.Name) + " " + TypeBadge(e.Type) + " (`" + e.ID + "`)\n")
			b.WriteString(EscapeMDBlock(e.Description) + "\n")
			if len(e.Tags) > 0 {
				b.WriteString("\n_Tags:_ `" + strings.Join(e.Tags, "`, `") + "`\n")
			}
			outRels := g.GetOutgoingRelations(e.ID)
			if len(outRels) > 0 {
				b.WriteString("\n_Connections:_\n")
				for _, r := range outRels {
					dstName := r.ToID
					if dst, ok := g.GetEntity(r.ToID); ok {
						dstName = EscapeMD(dst.Name)
					}
					b.WriteString("- `" + r.RelationType + "` -> **" + dstName + "**")
					if r.Description != "" {
						b.WriteString(" — " + EscapeMD(r.Description))
					}
					b.WriteByte('\n')
				}
			}
			b.WriteByte('\n')
		}
	}

	if !exportedAny {
		b.WriteString("_No matching worlds found._\n")
	}
	return b.String()
}
