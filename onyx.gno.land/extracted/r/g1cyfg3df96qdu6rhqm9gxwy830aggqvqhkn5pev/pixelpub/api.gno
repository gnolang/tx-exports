package pixelpub

import "strings"

// Read-only data API. These functions are free to query (vm/qeval) and can
// be called by other realms that import PixelPub. Fields are separated by
// "|" and records by new lines, so any client can parse them easily.

// CanvasData returns the current canvas as 1024 digits (row by row,
// top-left first). Each digit is a color from 0 to 8.
func CanvasData() string {
	return canvasString()
}

// PixelAt returns the color of one pixel, or -1 if x or y is outside the canvas.
func PixelAt(x, y int) int {
	if x < 0 || x >= Width || y < 0 || y >= Height {
		return -1
	}
	return rows[y].Colors[x]
}

// PixelInfo returns "color|owner|ownerName|timesPainted" for one pixel,
// or an empty string if x or y is outside the canvas.
func PixelInfo(x, y int) string {
	if x < 0 || x >= Width || y < 0 || y >= Height {
		return ""
	}
	row := rows[y]
	owner := row.Owners[x]
	name := ""
	if p, ok := painters[owner]; ok {
		name = p.Name
	}
	return itoa(row.Colors[x]) + "|" + owner + "|" + name + "|" + itoa(row.Counts[x])
}

// InfoData returns
// "season|theme|actions|totalPaints|seasonPaints|painters|toasts|width|height".
func InfoData() string {
	return strings.Join([]string{
		itoa(seasonNumber),
		seasonTheme,
		itoa(actions),
		itoa(totalPaints),
		itoa(seasonPaints),
		itoa(countPainters()),
		itoa(totalToasts),
		itoa(Width),
		itoa(Height),
	}, "|")
}

// LeaderData returns the top n painters, one per line:
// "address|name|pixelsOwned|seasonPaints|totalPaints|badgeIcons".
func LeaderData(n int) string {
	n = clamp(n, 1, 100)
	list := topPainters(n)
	lines := []string{}
	for i := 0; i < len(list) && i < n; i++ {
		p := list[i]
		lines = append(lines, strings.Join([]string{
			p.Addr, p.Name, itoa(p.Owned), itoa(p.SeasonPaints), itoa(p.Total), badgeIcons(p),
		}, "|"))
	}
	return strings.Join(lines, "\n")
}

// FeedData returns the n most recent events, newest first:
// "seq|address|name|kind|text".
func FeedData(n int) string {
	return eventsData(feed, clamp(n, 1, maxFeed))
}

// ToastData returns the n most recent toasts, newest first:
// "seq|address|name|kind|text".
func ToastData(n int) string {
	return eventsData(toasts, clamp(n, 1, maxToasts))
}

// PainterData returns
// "address|name|pixelsOwned|seasonPaints|totalPaints|toasts|crowns|rank|badgeIcons",
// or an empty string for an address that never interacted.
func PainterData(addr string) string {
	p, ok := painters[addr]
	if !ok {
		return ""
	}
	return strings.Join([]string{
		p.Addr, p.Name, itoa(p.Owned), itoa(p.SeasonPaints), itoa(p.Total),
		itoa(p.Toasts), itoa(p.Crowns), itoa(rankOf(addr)), badgeIcons(p),
	}, "|")
}

// SeasonCount returns how many seasons have been archived.
func SeasonCount() int {
	return len(archive)
}

// SeasonData returns an archived season (1-based):
// "number|theme|canvas|paints|painters|champion|championName|championPixels".
func SeasonData(number int) string {
	if number < 1 || number > len(archive) {
		return ""
	}
	s := archive[number-1]
	champName := ""
	if p, ok := painters[s.Champion]; ok {
		champName = p.Name
	}
	return strings.Join([]string{
		itoa(s.Number), s.Theme, s.Canvas, itoa(s.Paints), itoa(s.Painters),
		s.Champion, champName, itoa(s.ChampOwned),
	}, "|")
}

func eventsData(list []Event, n int) string {
	lines := []string{}
	for i := len(list) - 1; i >= 0 && len(lines) < n; i-- {
		e := list[i]
		name := ""
		if p, ok := painters[e.Addr]; ok {
			name = p.Name
		}
		lines = append(lines, strings.Join([]string{itoa(e.Seq), e.Addr, name, e.Kind, e.Text}, "|"))
	}
	return strings.Join(lines, "\n")
}

func clamp(n, lo, hi int) int {
	if n < lo {
		return lo
	}
	if n > hi {
		return hi
	}
	return n
}
