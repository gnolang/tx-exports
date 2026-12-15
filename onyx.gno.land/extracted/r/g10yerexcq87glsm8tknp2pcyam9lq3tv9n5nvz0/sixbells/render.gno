package sixbells

import (
	"strconv"
	"strings"
)

const sample = "110000" + "001100" + "001100" + "000011" + "000001" + "000011" + "000000"
const title = "# Six Bells\n\n"
const legend = "Each bell starts a four-hour shift in UTC. Each volunteer can cover one shift.\n\n"

var hours = [bells]string{"00", "04", "08", "12", "16", "20"}
var names = [7]string{"Ada", "Ben", "Cleo", "Dae", "Eli", "Fay", "You"}

func label(index int, lab bool) string {
	if index == 0 {
		return "OPEN"
	}
	if lab {
		return names[index-1]
	}
	return "V" + strconv.Itoa(index)
}

func report(masks []string, lab bool) string {
	s := solve(masks)
	out := "## " + strconv.Itoa(s.total) + " / 6 shifts covered\n\n"
	row := "| Shift start | 00 | 04 | 08 | 12 | 16 | 20 |\n|---|---|---|---|---|---|---|\n| Assigned |"
	var focus []string
	for i := 0; i < bells; i++ {
		row += " " + label(s.staff[i], lab) + " |"
		if s.need[i] == '1' {
			focus = append(focus, hours[i]+":00")
		}
	}
	out += row + "\n\n"
	if s.total == bells {
		return out + "**Full coverage.** Six different volunteers can hand off the day.\n\n"
	}
	k := len(focus)
	count := k - (bells - s.total)
	out += "**Where another volunteer would help** · " + strings.Join(focus, " / ") + " UTC\n\n"
	return out + "Shifts in this group · **" + strconv.Itoa(k) + "**  \nDistinct volunteers available across them · **" + strconv.Itoa(count) + "**  \nMinimum extra volunteers needed · **" + strconv.Itoa(bells-s.total) + "**\n\n"
}

func labView(base, bits string) string {
	masks := make([]string, len(names))
	if len(bits) != len(names)*bells {
		return "Invalid planner link. [Reset](" + base + ":lab)"
	}
	for i := 0; i < len(names); i++ {
		masks[i] = bits[i*bells : (i+1)*bells]
		if !valid(masks[i]) {
			return "Invalid planner link. [Reset](" + base + ":lab)"
		}
	}

	out := "## Practice roster\n\nToggle any cell below. The URL holds this example. No transaction is sent.\n\n"
	out += report(masks, true)
	if bits == sample {
		out += "> Can you fill the 04:00 gap by taking **00:00**? Try the last row.\n\n"
	}
	out += "| Available | 00 | 04 | 08 | 12 | 16 | 20 |\n|---|---|---|---|---|---|---|\n"
	for i := 0; i < len(names); i++ {
		row := "| " + names[i] + " |"
		for j := 0; j < bells; j++ {
			k := i*bells + j
			next, mark := "1", "–"
			if bits[k] == '1' {
				next, mark = "0", "yes"
			}
			row += " [" + mark + "](" + base + ":lab/" + bits[:k] + next + bits[k+1:] + ") |"
		}
		out += row + "\n"
	}
	return out + "\n[Reset example](" + base + ":lab) · [Open a real room](" + base + "$help&func=Open)\n"
}

func roomView(base, id string, b *board) string {
	out := "## Room " + id + " · " + b.day + " UTC\n\nHost `" + b.host.String() + "`\n\n"
	if b.locked() {
		out += "**Locked at 00:00 UTC.** Assignments are final.\n\n"
	} else {
		out += "Assignments can change until 00:00 UTC on the event day.\n\n"
		out += "[Offer or change availability](" + base + "$help&func=Offer&room=" + id + ")\n\n"
		out += "Use six bits in UTC order. `110000` offers 00 and 04. `000000` withdraws. Offers and account addresses are public.\n\n"
		if len(b.people) == limit {
			out += "**All 12 places taken.** Only existing volunteers can edit or withdraw.\n\n"
		}
	}
	out += report(b.masks, false)
	out += "| ID | Windows | Account |\n|---|---|---|\n"
	for i := 0; i < len(b.people); i++ {
		out += "| " + label(i+1, false) + " | `" + b.masks[i] + "` | `" + b.people[i].String() + "` |\n"
	}
	return out
}

// Render serves both the shareable practice board and live public rooms.
func Render(cur realm, path string) string {
	base := strings.TrimPrefix(cur.PkgPath(), "gno.land")
	top := title + legend + "[Home](" + base + ") · [Try the planner](" + base + ":lab)\n\n"
	if path == "lab" {
		return top + labView(base, sample)
	}
	if len(path) <= 46 && strings.HasPrefix(path, "lab/") {
		return top + labView(base, path[4:])
	}
	if path != "" {
		if len(path) <= 18 {
			id, err := strconv.Atoi(path)
			if err == nil && id > 0 && path == strconv.Itoa(id) {
				if b := lookup(id); b != nil {
					return top + roomView(base, path, b)
				}
			}
		}
		return top + "Room not found."
	}
	out := "## Six people. Six shifts. Still a gap?\n\nFind the missing coverage before a 24-hour event. [Try the example](" + base + ":lab) to see why a 00:00 volunteer can rescue 04:00.\n\n"
	out += "## Organize a day\n\n[Open a room](" + base + "$help&func=Open) with a future UTC date in YYYY-MM-DD form. Share the room link. Up to twelve accounts can offer windows. All offers are public. Do not attach coins.\n\n"
	out += "## Latest rooms\n\n"
	n := rooms.Size()
	if n == 0 {
		return top + out + "There are no rooms yet. Explore the practice roster above."
	}
	for i := n; i > 0 && i > n-5; i-- {
		id := strconv.Itoa(i)
		b := lookup(i)
		out += "- [Room " + id + " · " + b.day + "](" + base + ":" + id + ") · " + strconv.Itoa(len(b.people)) + " volunteers\n"
	}
	return top + out
}
