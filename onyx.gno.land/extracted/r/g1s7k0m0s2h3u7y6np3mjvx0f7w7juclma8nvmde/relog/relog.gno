package relog

import (
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
)

type Rec struct{ Seq int; Who, Body, Prev, Hash string }

var (
	logs []string
	body [][]Rec
)

func H(seq int, who, body, prev string) string {
	c := strconv.Itoa(seq) + "|" + strconv.Itoa(len(who)) + who + "|" +
		strconv.Itoa(len(body)) + body + "|" + prev
	return hex(sha256.Sum256([]byte(c)))
}

func idx(slug string) int {
	for i, s := range logs {
		if s == slug {
			return i
		}
	}
	return -1
}

func Open(cur realm, slug string) {
	if idx(slug) >= 0 {
		panic("relog: exists " + slug)
	}
	logs = append(logs, slug)
	body = append(body, nil)
}

func Add(cur realm, slug, text string) int {
	i := idx(slug)
	if i < 0 {
		panic("relog: no log " + slug)
	}
	rs := body[i]
	prev, seq := "genesis", len(rs)+1
	if seq > 1 {
		prev = rs[seq-2].Hash
	}
	who := unsafe.CurrentRealm().Address().String()
	rs = append(rs, Rec{seq, who, text, prev, H(seq, who, text, prev)})
	body[i] = rs
	return seq
}

func Head(slug string) string {
	i := idx(slug)
	if i < 0 || len(body[i]) == 0 {
		return "genesis"
	}
	return body[i][len(body[i])-1].Hash
}

func Count(slug string) int {
	i := idx(slug)
	if i < 0 {
		return -1
	}
	return len(body[i])
}

func Verify(slug string) int {
	i := idx(slug)
	if i < 0 {
		return -1
	}
	prev := "genesis"
	for n, r := range body[i] {
		if r.Prev != prev || H(r.Seq, r.Who, r.Body, r.Prev) != r.Hash {
			return n + 1
		}
		prev = r.Hash
	}
	return 0
}

func Render(path string) string {
	s := strings.Trim(path, "/")
	if s == "" {
		out := "# relog\n\nAppend-only logs, each a hash chain.\n\n"
		for _, g := range logs {
			out += "* " + g + " — " + strconv.Itoa(Count(g)) + " records, head " + short(Head(g)) + "\n"
		}
		return out
	}
	if idx(s) < 0 {
		return "relog: no log " + s + "\n"
	}
	out := "# " + s + "\n\n"
	out += "records: " + strconv.Itoa(Count(s)) + "  \n"
	out += "head: " + Head(s) + "  \n"
	if b := Verify(s); b == 0 {
		out += "chain: intact\n\n"
	} else {
		out += "chain: broken at #" + strconv.Itoa(b) + "\n\n"
	}
	for _, r := range body[idx(s)] {
		out += strconv.Itoa(r.Seq) + ". " + strings.ReplaceAll(r.Body, "\n", " ") +
			"  (" + short(r.Who) + ", " + short(r.Hash) + ")\n"
	}
	return out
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
