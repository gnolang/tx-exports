// Package bellrope is a Belfry demo realm. Pulling the rope sets a short
// reading that another realm, belltower, prints on its own page. So a call to
// bellrope changes belltower's page without any call to belltower: the kind of
// indirect change Belfry's sweep finds by re-reading watched pages.
package bellrope

import (
	"chain/runtime"
	"strconv"
	"strings"
)

const maxReading = 80

var (
	reading string
	pulls   int
	by      address
	at      int64
)

// Pull sets the rope's reading. Anyone may call it.
func Pull(cur realm, text string) {
	text = strings.TrimSpace(text)
	if text == "" {
		panic("reading is empty")
	}
	if len(text) > maxReading {
		panic("reading is longer than " + strconv.Itoa(maxReading) + " bytes")
	}
	for _, r := range text {
		if r < 0x20 || r == 0x7f {
			panic("reading contains a control character")
		}
	}
	reading = text
	pulls++
	by = cur.Previous().Address()
	at = runtime.ChainHeight()
}

// Reading is what belltower prints; empty until the first pull.
func Reading() string { return reading }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Bell rope\n\n")
	b.WriteString("A Belfry demo realm. Pulling this rope changes the page of another realm, `belltower`, which prints the reading.\n\n")
	b.WriteString("## Reading\n\n")
	if pulls == 0 {
		b.WriteString("_The rope has not been pulled._\n")
		return b.String()
	}
	b.WriteString(reading + "\n\n")
	b.WriteString("Pulls: " + strconv.Itoa(pulls) + " · last at block " + strconv.FormatInt(at, 10) + " by `" + by.String() + "`\n")
	return b.String()
}
