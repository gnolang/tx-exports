package streak

import (
	"strconv"
	"strings"
)

// RenderProgressBar renders a deterministic UTF-8 block progress bar:
// e.g. "[██████░░░░] 6/10 (60%)".
func RenderProgressBar(current, target, width int) string {
	if width <= 0 {
		width = 10
	}
	if target <= 0 {
		return "[" + strings.Repeat("░", width) + "] 0/0 (0%)"
	}

	clamped := current
	if clamped < 0 {
		clamped = 0
	}
	if clamped > target {
		clamped = target
	}

	filled := (clamped * width) / target
	if filled > width {
		filled = width
	}
	pct := (clamped * 100) / target

	var sb strings.Builder
	sb.WriteString("[")
	sb.WriteString(strings.Repeat("█", filled))
	sb.WriteString(strings.Repeat("░", width-filled))
	sb.WriteString("] ")
	sb.WriteString(strconv.Itoa(clamped))
	sb.WriteString("/")
	sb.WriteString(strconv.Itoa(target))
	sb.WriteString(" (")
	sb.WriteString(strconv.Itoa(pct))
	sb.WriteString("%)")
	return sb.String()
}

// RenderStreakGrid renders a deterministic contribution heatmap grid of target
// slots wrapped at cols per row (defaults to 7, like a weekly habit calendar).
// Completed slots render as green, the next pending slot renders as yellow
// (or red if expired), and remaining future slots render as white.
func RenderStreakGrid(count, target, cols int, expired bool) string {
	if target <= 0 {
		return ""
	}
	if cols <= 0 {
		cols = 7
	}
	if count < 0 {
		count = 0
	}
	if count > target {
		count = target
	}

	var sb strings.Builder
	for i := 0; i < target; i++ {
		if i > 0 && i%cols == 0 {
			sb.WriteString("\n")
		}
		if i < count {
			sb.WriteString("🟩")
		} else if i == count {
			if expired {
				sb.WriteString("🟥")
			} else {
				sb.WriteString("🟨")
			}
		} else {
			sb.WriteString("⬜")
		}
	}
	return sb.String()
}

// FormatDuration formats a non-negative duration in seconds into a compact
// deterministic string such as "2d 4h 15m", "3h 20m", "12m 5s", or "0s".
func FormatDuration(secs int64) string {
	if secs <= 0 {
		return "0s"
	}
	days := secs / 86400
	rem := secs % 86400
	hours := rem / 3600
	rem = rem % 3600
	mins := rem / 60
	s := rem % 60

	var parts []string
	if days > 0 {
		parts = append(parts, strconv.FormatInt(days, 10)+"d")
	}
	if hours > 0 {
		parts = append(parts, strconv.FormatInt(hours, 10)+"h")
	}
	if mins > 0 {
		parts = append(parts, strconv.FormatInt(mins, 10)+"m")
	}
	if s > 0 && days == 0 && hours == 0 {
		parts = append(parts, strconv.FormatInt(s, 10)+"s")
	}
	if len(parts) == 0 {
		return "0s"
	}
	return strings.Join(parts, " ")
}

// RenderSummary returns a compact Markdown snippet summarizing tracker progress,
// status, countdown, and contribution grid.
func (t *Tracker) RenderSummary(nowUnix int64) string {
	eff := t.EffectiveStatus(nowUnix)
	var sb strings.Builder
	sb.WriteString("`" + RenderProgressBar(t.Count, t.TargetCount, 12) + "`")
	switch eff {
	case StatusCompleted:
		sb.WriteString(" · **COMPLETED**")
	case StatusExpired:
		sb.WriteString(" · **EXPIRED**")
	default:
		sb.WriteString(" · **ACTIVE** · Window left: **" + FormatDuration(t.RemainingSecs(nowUnix)) + "**")
	}
	sb.WriteString("\n\n")
	sb.WriteString(RenderStreakGrid(t.Count, t.TargetCount, 7, eff == StatusExpired))
	return sb.String()
}
