package emerge_xmas

import (
	"strconv"
	"time"
)

// Render: the event, how to get the shirt, and the latest owners.
func Render(path string) string {
	state := "**On now.** Ends " + day(closes) + "."
	if now() < opens {
		state = "Opens " + day(opens) + "."
	} else if !open() {
		state = "**Over.** No more shirts will ever be made."
	}
	s := "# Emerge Christmas Shirt 2026\n\n" + state + "\n\n" +
		"A numbered shirt for everyone who played during the Christmas event. It stays with your address: it cannot be sent or sold.\n\n" +
		"1. Make an Emerge profile and check in (the game does this after your first saved match).\n" +
		"2. Play " + strconv.Itoa(Need) + " more matches.\n3. Claim it in Gno.land, inside the game.\n\n" +
		"**Shirts made: " + strconv.Itoa(shirts.Size()) + "**\n\n"
	n := 0
	numbered.ReverseIterate("", "", func(k string, v any) bool {
		if n == 0 {
			s += "| # | Player |\n|---|---|\n"
		}
		num, _ := strconv.Atoi(k)
		s += "| " + strconv.Itoa(num) + " | " + v.(string) + " |\n"
		n++
		return n >= 30
	})
	return s
}

func day(t int64) string { return time.Unix(t, 0).UTC().Format("2 January 2006") }
