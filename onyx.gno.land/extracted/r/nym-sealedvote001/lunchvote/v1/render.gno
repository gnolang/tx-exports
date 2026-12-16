package lunchvote

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const maxRenderItems = 20

// Render renders bounded, sanitized markdown views for the lunchvote realm:
//   - ""         -> overview and latest polls (up to maxRenderItems)
//   - "<pollID>" -> poll detail, commitment/reveal counts, and tallied results
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	return renderPoll(path)
}

func renderBasePath() string {
	dom := engine.Domain()
	idx := strings.Index(dom, "/")
	if idx == -1 {
		return ""
	}
	return dom[idx:]
}

func renderHome() string {
	height := runtime.ChainHeight()
	status := "(uninitialized)"
	if initialized {
		status = "initialized"
	}

	var b strings.Builder
	b.WriteString("# LunchVote SealedBallot\n\n")
	b.WriteString("- Domain: ")
	b.WriteString(sanitize.InlineCode(engine.Domain()))
	b.WriteString("\n- Status: ")
	b.WriteString(sanitize.InlineCode(status))
	b.WriteString("\n- Current Height: ")
	b.WriteString(strconv.FormatInt(height, 10))
	b.WriteString("\n- Total Polls: ")
	total := PollCount()
	b.WriteString(strconv.Itoa(total))
	b.WriteString("\n\n## Polls\n\n")

	if total == 0 {
		b.WriteString("No polls created yet.\n")
		return b.String()
	}

	offset := 0
	if total > maxRenderItems {
		offset = total - maxRenderItems
	}
	items := ListPolls(offset, maxRenderItems)

	base := renderBasePath()
	for i := len(items) - 1; i >= 0; i-- {
		s := items[i]
		phase, _ := engine.Phase(s.ID, height)
		b.WriteString("- [")
		b.WriteString(sanitize.InlineText(s.Title))
		b.WriteString("](")
		b.WriteString(base)
		b.WriteString(":")
		b.WriteString(s.ID)
		b.WriteString(") — ")
		b.WriteString(phase.String())
		b.WriteString(" | commits: ")
		b.WriteString(strconv.Itoa(s.CommitCount))
		b.WriteString(" | reveals: ")
		b.WriteString(strconv.Itoa(s.RevealCount))
		b.WriteString("\n")
	}

	if total > maxRenderItems {
		b.WriteString("\nShowing latest ")
		b.WriteString(strconv.Itoa(maxRenderItems))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(total))
		b.WriteString(" polls.\n")
	}
	return b.String()
}

func renderPoll(pollID string) string {
	s, ok := GetPoll(pollID)
	if !ok {
		return "# Poll Not Found\n\nUnknown poll: " + sanitize.InlineCode(pollID) + "\n"
	}

	height := runtime.ChainHeight()
	phase, _ := engine.Phase(s.ID, height)

	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(sanitize.InlineText(s.Title))
	b.WriteString("\n\n")
	b.WriteString("- Poll ID: ")
	b.WriteString(sanitize.InlineCode(s.ID))
	b.WriteString("\n- Phase: ")
	b.WriteString(phase.String())
	b.WriteString("\n- Creator: ")
	b.WriteString(sanitize.InlineCode(s.Creator.String()))
	b.WriteString("\n- Current Height: ")
	b.WriteString(strconv.FormatInt(height, 10))
	b.WriteString("\n- Commit Window: [")
	b.WriteString(strconv.FormatInt(s.StartHeight, 10))
	b.WriteString(", ")
	b.WriteString(strconv.FormatInt(s.CommitEndHeight, 10))
	b.WriteString(")\n- Reveal Window: [")
	b.WriteString(strconv.FormatInt(s.CommitEndHeight, 10))
	b.WriteString(", ")
	b.WriteString(strconv.FormatInt(s.RevealEndHeight, 10))
	b.WriteString(")\n- Quorum: ")
	b.WriteString(strconv.FormatUint(s.Quorum, 10))
	b.WriteString("\n- Commits: ")
	b.WriteString(strconv.Itoa(s.CommitCount))
	b.WriteString("\n- Reveals: ")
	b.WriteString(strconv.Itoa(s.RevealCount))
	b.WriteString("\n")

	if s.Description != "" {
		b.WriteString("\n## Description\n\n")
		b.WriteString(sanitize.InlineText(s.Description))
		b.WriteString("\n")
	}

	b.WriteString("\n## Options\n\n")
	for i, opt := range s.Options {
		b.WriteString(strconv.Itoa(i))
		b.WriteString(". ")
		b.WriteString(sanitize.InlineText(opt))
		b.WriteString(" — ")
		b.WriteString(strconv.FormatUint(s.Counts[i], 10))
		b.WriteString(" votes\n")
	}

	if s.Finalized {
		b.WriteString("\n## Finalized Result\n\n")
		b.WriteString("- Tallied At Height: ")
		b.WriteString(strconv.FormatInt(s.TalliedAtHeight, 10))
		b.WriteString("\n- Quorum Met: ")
		b.WriteString(strconv.FormatBool(s.QuorumMet))
		b.WriteString("\n- Winners: ")
		if !s.QuorumMet || len(s.WinningIndices) == 0 {
			b.WriteString("None\n")
		} else {
			for idx, winIdx := range s.WinningIndices {
				if idx > 0 {
					b.WriteString(", ")
				}
				b.WriteString(sanitize.InlineText(s.Options[winIdx]))
			}
			b.WriteString("\n")
		}
	}

	b.WriteString("\n[Back to LunchVote](")
	b.WriteString(renderBasePath())
	b.WriteString(")\n")
	return b.String()
}
