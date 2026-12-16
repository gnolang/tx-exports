package bchrelay

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// Render shows the relay's view of Bitcoin Cash in gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Bitcoin Cash, verified by Gno\n\n")
	b.WriteString("Every header below was checked inside this realm: it links to its parent, ")
	b.WriteString("carries the difficulty Bitcoin Cash requires at its height, and meets it. ")
	b.WriteString("Nothing is paid with Bitcoin Cash yet.\n\n")
	b.WriteString(ufmt.Sprintf("- **Best block:** %d `%s`\n", tipHeight, hashHex(tip.Hash)))
	b.WriteString(ufmt.Sprintf("- **Checkpoint:** %d `%s`\n", uint64(checkpointHeight), hashHex(checkpoint)))
	b.WriteString(ufmt.Sprintf("- **Stored window:** %d – %d (%d blocks)\n\n", lowest, tipHeight, blocks.Size()))
	b.WriteString("| Height | Hash | Time (UTC) | Bits |\n|---|---|---|---|\n")
	count := 0
	blocks.ReverseIterate("", "", func(k string, v any) bool {
		e := v.(*entry)
		ts := time.Unix(int64(e.time()), 0).UTC().Format("2006-01-02 15:04")
		hh := hashHex(e.Hash)
		bitsHex := strconv.FormatUint(uint64(e.bits()), 16)
		b.WriteString(ufmt.Sprintf("| %d | `…%s` | %s | %s |\n", keyHeight(k), hh[len(hh)-16:], ts, strings.Repeat("0", 8-len(bitsHex))+bitsHex))
		count++
		return count >= 10
	})
	return b.String()
}
