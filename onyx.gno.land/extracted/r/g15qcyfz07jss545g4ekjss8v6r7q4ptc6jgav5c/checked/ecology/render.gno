package ecology

import (
	"chain/runtime"
	"strconv"
)

// Render lists the claims, newest first, with their status at this block.
func Render(path string) string {
	h := runtime.ChainHeight()
	s := "# Checked ecology: claims\n\n" +
		"Each claim says what 1,000 generations of the replicator give; the chain re-runs one interval only when someone challenges it. " +
		"A claim is open for " + strconv.Itoa(Window) + " blocks, then final unless struck. Bond: at least 1 GNOT (testnet). Block " + strconv.FormatInt(h, 10) + ".\n\n" +
		"| id | topic | status | posted | checks | note |\n|---|---|---|---|---|---|\n"
	for i := book.Len() - 1; i >= 0 && i >= book.Len()-100; i-- {
		c := book.Get(i)
		st := book.Status(i, h)
		if st == "struck" {
			st += " at block " + strconv.FormatInt(c.StruckAt, 10) + " (interval " + strconv.Itoa(c.Interval) + ")"
		}
		if st == "open" {
			st += " until block " + strconv.FormatInt(c.Posted+Window, 10)
		}
		s += "| " + strconv.Itoa(i) + " | " + c.Topic + " | " + st + " | " + strconv.FormatInt(c.Posted, 10) + " | " + strconv.Itoa(c.Checks) + " | " + c.Note + " |\n"
	}
	return s
}
