// Package bellspike is a throwaway realm for the watcher spike: a tiny notice
// board whose Render also prints the current height, so the relay has to tell
// a real change from a volatile line.
package bellspike

import (
	"chain/runtime"
	"strconv"
	"strings"
)

var notices []string

// Post appends a notice. Anyone may call it.
func Post(cur realm, text string) {
	text = strings.TrimSpace(text)
	if text == "" || len(text) > 140 {
		panic("notice must be 1-140 characters")
	}
	caller := cur.Previous().Address()
	notices = append(notices, text+" (by "+caller.String()[:10]+"…)")
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Bell spike\n\n")
	b.WriteString("Current height: " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n")
	b.WriteString("## Notices\n\n")
	if len(notices) == 0 {
		b.WriteString("_No notices yet._\n")
	}
	for i, n := range notices {
		b.WriteString("- #" + strconv.Itoa(i+1) + " " + n + "\n")
	}
	return b.String()
}
