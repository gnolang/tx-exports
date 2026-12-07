package entrylog

import (
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
)

type Rec struct{ N int; Who, Body, Prev, Hash string }

var entries []Rec

func H(n int, who, body, prev string) string {
	c := strconv.Itoa(n) + "|" + strconv.Itoa(len(who)) + who + "|" +
		strconv.Itoa(len(body)) + body + "|" + prev
	return hex(sha256.Sum256([]byte(c)))
}

func Add(cur realm, body string) int {
	prev, n := "genesis", len(entries)+1
	if n > 1 {
		prev = entries[n-2].Hash
	}
	who := unsafe.CurrentRealm().Address().String()
	entries = append(entries, Rec{n, who, body, prev, H(n, who, body, prev)})
	return n
}

func Count() int { return len(entries) }

func Head() string {
	if len(entries) == 0 {
		return "genesis"
	}
	return entries[len(entries)-1].Hash
}

func Verify() int {
	prev := "genesis"
	for i, r := range entries {
		if r.Prev != prev || H(r.N, r.Who, r.Body, r.Prev) != r.Hash {
			return i + 1
		}
		prev = r.Hash
	}
	return 0
}

func Render(path string) string {
	s := "# EntryLog\n\nA hash-chained log: each entry commits to the one before it,\n"
	s += "so an edit to any past entry breaks the chain at that point.\n\n"
	s += "* entries: " + strconv.Itoa(len(entries)) + "\n"
	s += "* head: " + short(Head()) + "\n"
	if b := Verify(); b == 0 {
		s += "* chain: intact\n\n"
	} else {
		s += "* chain: broken at #" + strconv.Itoa(b) + "\n\n"
	}
	for _, r := range entries {
		s += strconv.Itoa(r.N) + ". " + strings.ReplaceAll(r.Body, "\n", " ") +
			" — " + short(r.Hash) + "\n"
	}
	return s
}

func short(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}

func hex(b [32]byte) string {
	const d = "0123456789abcdef"
	out := make([]byte, 64)
	for i, v := range b {
		out[i*2] = d[v>>4]
		out[i*2+1] = d[v&15]
	}
	return string(out)
}
