// Package bellboard is Belfry's demo page: a village notice board anyone can
// post to. Its page also prints the block it was read at, so it changes every
// block by itself; a watcher should ring only when a notice is posted.
//
// Bellboard knows nothing about Belfry.
package bellboard

import (
	"chain/runtime"
	"strconv"
	"strings"
)

var notices []string

// Post pins a notice to the board, newest first. Anyone may call it.
func Post(cur realm, text string) {
	text = strings.TrimSpace(text)
	if text == "" || len(text) > 140 || strings.ContainsAny(text, "\n\r") {
		panic("a notice is one line of 1-140 characters")
	}
	notices = append(notices, text)
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Village board\n\n")
	b.WriteString("Read at block " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n")
	b.WriteString("## Notices\n\n")
	if len(notices) == 0 {
		b.WriteString("_Nothing pinned yet._\n")
	}
	for i := len(notices) - 1; i >= 0; i-- {
		b.WriteString("- " + notices[i] + "\n")
	}
	return b.String()
}
