package seedbeat

import (
	"strconv"
	"strings"

	"gno.land/p/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the native gnoweb Markdown & inline SVG interface for Seedbeat Studio.
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "leaderboard" {
		return renderLeaderboard()
	}
	if strings.HasPrefix(clean, "k/") {
		idStr := strings.TrimPrefix(clean, "k/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Pattern Not Found\n\nInvalid ID."
		}
		rec, ok := getRecord(id)
		if !ok {
			return "# Pattern Not Found\n\nNo Pattern exists with ID #" + idStr + "."
		}
		return renderDetail(rec)
	}
	return "# Seedbeat Studio\n\nUnknown route. [Back to Gallery](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat)"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Seedbeat Studio — Folded Sound & Emblem\n\n")
	b.WriteString("Deterministic on-chain emblem SVG + polyphonic WebAudio synth patches on Gno.land.\n\n")
	b.WriteString(ufmt.Sprintf("**Total Patterns:** %d · **Total Folds:** %d · **Total Tips:** %d ugnot · [Hall of Folds](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:leaderboard)\n\n",
		nextID, totalRemixes, totalTips))

	// Featured latest 3 inline SVG cards so gnoweb stays responsive and gas-light.
	b.WriteString("## Latest Folds\n\n")
	featured := 0
	records.ReverseIterate("", "", func(_ string, val interface{}) bool {
		if featured >= 3 {
			return true
		}
		rec := val.(*Record)
		b.WriteString(ufmt.Sprintf("### [#%d — %s](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:k/%d) (Gen %d)\n\n",
			rec.ID, rec.Title, rec.ID, rec.Generation))
		b.WriteString(seedbeat.RenderMarkdown(rec.Patch, rec.Generation, rec.Title))
		b.WriteString("\n\n")
		b.WriteString(ufmt.Sprintf("%d-fold %s · %s · %s · %d BPM · %d remixes · %d ugnot tips\n\n",
			rec.Patch.Symmetry,
			seedbeat.PaletteName(rec.Patch.Palette),
			seedbeat.ScaleName(rec.Patch.Scale),
			seedbeat.WaveName(rec.Patch.Wave),
			rec.Patch.BPM,
			rec.RemixCount,
			rec.TipsUgnot,
		))
		featured++
		return false
	})

	b.WriteString("## All Patterns\n\n")
	b.WriteString("| ID | Title | Gen | Symmetry | Palette | Scale | BPM | Folds | Tips (ugnot) |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|---|\n")
	shown := 0
	records.ReverseIterate("", "", func(_ string, val interface{}) bool {
		if shown >= 30 {
			return true
		}
		rec := val.(*Record)
		b.WriteString(ufmt.Sprintf("| [#%d](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:k/%d) | %s | %d | %d-fold | %s | %s | %d | %d | %d |\n",
			rec.ID,
			rec.ID,
			rec.Title,
			rec.Generation,
			rec.Patch.Symmetry,
			seedbeat.PaletteName(rec.Patch.Palette),
			seedbeat.ScaleName(rec.Patch.Scale),
			rec.Patch.BPM,
			rec.RemixCount,
			rec.TipsUgnot,
		))
		shown++
		return false
	})

	return b.String()
}

func renderDetail(rec *Record) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← Gallery](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat) · [Hall of Folds](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:leaderboard)\n\n"))
	b.WriteString(ufmt.Sprintf("# #%d — %s\n\n", rec.ID, rec.Title))
	b.WriteString(seedbeat.RenderMarkdown(rec.Patch, rec.Generation, rec.Title))
	b.WriteString("\n\n")

	lineage := "Genesis Original (Gen 1)"
	if rec.ParentA > 0 && rec.ParentB > 0 {
		lineage = ufmt.Sprintf("Folded from [#%d](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:k/%d) × [#%d](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:k/%d) (Gen %d)",
			rec.ParentA, rec.ParentA, rec.ParentB, rec.ParentB, rec.Generation)
	}

	b.WriteString("## Lineage & Identity\n\n")
	b.WriteString(ufmt.Sprintf("- **Lineage:** %s\n", lineage))
	b.WriteString(ufmt.Sprintf("- **Creator:** `%s`\n", rec.Creator.String()))
	b.WriteString(ufmt.Sprintf("- **Block Height:** %d\n", rec.CreatedAt))
	b.WriteString(ufmt.Sprintf("- **Child Folds:** %d\n", rec.RemixCount))
	b.WriteString(ufmt.Sprintf("- **Tips Earned:** %d ugnot\n\n", rec.TipsUgnot))
	b.WriteString("### Fold tree\n\n")
	appendLineage(&b, rec, 0)
	b.WriteString("\n")

	b.WriteString("## Synth & Emblem Genome\n\n")
	b.WriteString(ufmt.Sprintf("- **Symmetry:** %d-fold (%d layers, %d° twist)\n",
		rec.Patch.Symmetry, rec.Patch.Layers, rec.Patch.Twist))
	b.WriteString(ufmt.Sprintf("- **Palette:** %s\n", seedbeat.PaletteName(rec.Patch.Palette)))
	b.WriteString(ufmt.Sprintf("- **Scale:** %s\n", seedbeat.ScaleName(rec.Patch.Scale)))
	b.WriteString(ufmt.Sprintf("- **Timbre:** %s\n", seedbeat.WaveName(rec.Patch.Wave)))
	b.WriteString(ufmt.Sprintf("- **Tempo:** %d BPM\n", rec.Patch.BPM))
	b.WriteString(ufmt.Sprintf("- **Lead Steps (16):** `%s`\n", formatMask(rec.Patch.LeadMask)))
	b.WriteString(ufmt.Sprintf("- **Bass Steps (16):** `%s`\n", formatMask(rec.Patch.BassMask)))
	b.WriteString(ufmt.Sprintf("- **Encoded Patch:** `%s`\n", rec.Patch.Encode()))

	return b.String()
}

func appendLineage(b *strings.Builder, rec *Record, depth int) {
	b.WriteString(strings.Repeat("  ", depth))
	b.WriteString(ufmt.Sprintf("- [#%d %s](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:k/%d) (Gen %d)\n", rec.ID, rec.Title, rec.ID, rec.Generation))
	if depth >= 8 {
		return
	}
	if rec.ParentA > 0 {
		appendLineage(b, mustGetRecord(rec.ParentA), depth+1)
	}
	if rec.ParentB > 0 {
		appendLineage(b, mustGetRecord(rec.ParentB), depth+1)
	}
}

func renderLeaderboard() string {
	var list []*Record
	records.Iterate("", "", func(_ string, val interface{}) bool {
		list = append(list, val.(*Record))
		return false
	})
	// Simple insertion sort by (TipsUgnot desc, RemixCount desc, ID asc).
	for i := 1; i < len(list); i++ {
		cur := list[i]
		j := i - 1
		for j >= 0 && betterRank(cur, list[j]) {
			list[j+1] = list[j]
			j--
		}
		list[j+1] = cur
	}

	var b strings.Builder
	b.WriteString("[← Gallery](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat)\n\n")
	b.WriteString("# Hall of Folds\n\n")
	b.WriteString("| Rank | Pattern | Gen | Creator | Child Folds | Tips (ugnot) |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	for i, rec := range list {
		if i >= 25 {
			break
		}
		b.WriteString(ufmt.Sprintf("| %d | [#%d %s](/r/g1l4u9g3rvu9rhg9tg8laj2qsrg4hh43yal0339e/seedbeat:k/%d) | %d | `%s` | %d | %d |\n",
			i+1, rec.ID, rec.Title, rec.ID, rec.Generation, shortAddr(rec.Creator), rec.RemixCount, rec.TipsUgnot))
	}
	return b.String()
}

func betterRank(a, b *Record) bool {
	if a.TipsUgnot != b.TipsUgnot {
		return a.TipsUgnot > b.TipsUgnot
	}
	if a.RemixCount != b.RemixCount {
		return a.RemixCount > b.RemixCount
	}
	return a.ID < b.ID
}

func formatMask(mask uint16) string {
	var out strings.Builder
	for i := uint(0); i < 16; i++ {
		if (mask & (uint16(1) << i)) != 0 {
			out.WriteByte('#')
		} else {
			out.WriteByte('.')
		}
	}
	return out.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + ".." + s[len(s)-4:]
}
