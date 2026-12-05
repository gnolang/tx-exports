package minstrel

import (
	"strconv"
	"strings"
)

// jsonString quotes s as a JSON string.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString("\\\"")
		case '\\':
			b.WriteString("\\\\")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if r < 0x20 {
				h := strconv.FormatInt(int64(r), 16)
				b.WriteString("\\u" + strings.Repeat("0", 4-len(h)) + h)
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}

func songJSON(s *Song) string {
	var b strings.Builder
	b.WriteString("{\"id\":" + strconv.Itoa(s.ID))
	b.WriteString(",\"title\":" + jsonString(s.Title))
	b.WriteString(",\"composer\":" + jsonString(s.Composer.String()))
	b.WriteString(",\"composerName\":" + jsonString(bardName(s.Composer)))
	b.WriteString(",\"bpm\":" + strconv.Itoa(s.BPM))
	b.WriteString(",\"lead\":" + jsonString(s.Lines[0]))
	b.WriteString(",\"harmony\":" + jsonString(s.Lines[1]))
	b.WriteString(",\"bass\":" + jsonString(s.Lines[2]))
	b.WriteString(",\"drums\":" + jsonString(s.Lines[3]))
	b.WriteString(",\"steps\":" + strconv.Itoa(s.Steps))
	b.WriteString(",\"notes\":" + strconv.Itoa(s.Notes))
	b.WriteString(",\"parent\":" + strconv.Itoa(s.Parent))
	b.WriteString(",\"remixes\":[")
	for i, r := range s.Remixes {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.Itoa(r))
	}
	b.WriteString("],\"toasts\":" + strconv.Itoa(s.Toasts))
	b.WriteString(",\"tips\":" + strconv.FormatInt(s.Tips, 10))
	b.WriteString(",\"height\":" + strconv.FormatInt(s.Height, 10))
	b.WriteString(",\"time\":" + jsonString(s.Time.UTC().Format("2006-01-02T15:04:05Z")))
	b.WriteByte('}')
	return b.String()
}

// SongJSON returns one song as a JSON object, or "null".
func SongJSON(id int) string {
	s, ok := getSong(id)
	if !ok {
		return "null"
	}
	return songJSON(s)
}

// ListJSON returns a page of songs as a JSON object
// {"total":N,"songs":[...]}. order is "new" (newest first) or "top"
// (most toasted first). limit is capped at 50.
func ListJSON(order string, offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	var list []*Song
	if order == "top" {
		list = topSongs(offset, limit)
	} else {
		list = newSongs(offset, limit)
	}
	var b strings.Builder
	b.WriteString("{\"total\":" + strconv.Itoa(lastID) + ",\"songs\":[")
	for i, s := range list {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(songJSON(s))
	}
	b.WriteString("]}")
	return b.String()
}

// StatsJSON returns the songbook totals as JSON.
func StatsJSON() string {
	return "{\"songs\":" + strconv.Itoa(lastID) + ",\"bards\":" + strconv.Itoa(bards.Size()) +
		",\"notes\":" + strconv.Itoa(totalNote) + ",\"toasts\":" + strconv.Itoa(totalToas) +
		",\"tips\":" + strconv.FormatInt(totalTips, 10) + ",\"studio\":" + jsonString(studioURL) + "}"
}
