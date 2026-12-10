package chalkwall

import (
	"strconv"
	"strings"
	"time"
)

const rankBase = 1000000000

// rankKey orders painters by pixels painted (desc), then address (asc).
func rankKey(pixels int, addr address) string {
	return pad(rankBase-pixels, 10) + ":" + string(addr)
}

// idKey is the avl key of a painter id.
func idKey(id uint32) string {
	return pad(int(id), 10)
}

func pad(n, width int) string {
	s := strconv.Itoa(n)
	for len(s) < width {
		s = "0" + s
	}
	return s
}

func trimDomain(pkgPath string) string {
	if i := strings.Index(pkgPath, "/"); i >= 0 {
		return pkgPath[i:]
	}
	return pkgPath
}

func shortAddr(addr address) string {
	s := string(addr)
	if len(s) <= 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func humanDuration(d time.Duration) string {
	if d <= 0 {
		return "now"
	}
	secs := int(d / time.Second)
	if d%time.Second != 0 {
		secs++
	}
	switch {
	case secs < 60:
		return strconv.Itoa(secs) + "s"
	case secs < 3600:
		return strconv.Itoa(secs/60) + "m " + strconv.Itoa(secs%60) + "s"
	case secs < 86400:
		return strconv.Itoa(secs/3600) + "h " + strconv.Itoa((secs%3600)/60) + "m"
	default:
		return strconv.Itoa(secs/86400) + "d " + strconv.Itoa((secs%86400)/3600) + "h"
	}
}

func ago(unix int64, now time.Time) string {
	if unix == 0 {
		return "never"
	}
	d := now.Sub(time.Unix(unix, 0))
	if d < time.Second {
		return "just now"
	}
	return humanDuration(d) + " ago"
}

// tileName gives a chess-like name to a tile: columns A.., rows 1...
func tileName(tx, ty int) string {
	return string(rune('A'+tx)) + strconv.Itoa(ty+1)
}

func percent(n, total int) string {
	if total == 0 {
		return "0%"
	}
	tenths := n * 1000 / total
	return strconv.Itoa(tenths/10) + "." + strconv.Itoa(tenths%10) + "%"
}
