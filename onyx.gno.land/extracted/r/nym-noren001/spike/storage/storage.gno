// Package storage is a Phase 0 spike for Noren (test T-13): it compares the
// storage deposit of one tree entry per supporter with supporters packed into
// shared fixed-size chunks.
package storage

import (
	"strings"

	"gno.land/p/nt/avl/v0"
)

// chunkSize bounds how many packed records share one string, so gas for a
// rewrite stays bounded as a page grows.
const chunkSize = 64

var (
	perFan avl.Tree // page/fan -> packed record

	chunks   avl.Tree // page/chunkIndex -> packed records, one per line
	chunkLen avl.Tree // page/chunkIndex -> number of records in the chunk
	pageLen  avl.Tree // page -> total records
)

// AddPerFan stores one supporter record as its own tree entry.
func AddPerFan(cur realm, page, fan, rec string) {
	perFan.Set(page+"/"+fan, rec)
}

func count(t *avl.Tree, k string) int {
	if v := t.Get(k); v != nil {
		return v.(int)
	}
	return 0
}

// AddPacked appends one supporter record to the page's current chunk.
func AddPacked(cur realm, page, fan, rec string) {
	n := count(&pageLen, page)
	key := page + "/" + itoa(n/chunkSize)
	prev := ""
	if v := chunks.Get(key); v != nil {
		prev = v.(string)
	}
	chunks.Set(key, prev+fan+"|"+rec+"\n")
	chunkLen.Set(key, count(&chunkLen, key)+1)
	pageLen.Set(page, n+1)
}

// HasPacked reports whether fan appears in any of page's chunks.
func HasPacked(page, fan string) bool {
	n := count(&pageLen, page)
	for i := 0; i*chunkSize < n; i++ {
		if v := chunks.Get(page + "/" + itoa(i)); v != nil && strings.Contains(v.(string), fan+"|") {
			return true
		}
	}
	return false
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	s := ""
	for i > 0 {
		s = string(rune('0'+i%10)) + s
		i /= 10
	}
	return s
}

// Render is required for a realm page.
func Render(_ string) string { return "# storage spike" }
