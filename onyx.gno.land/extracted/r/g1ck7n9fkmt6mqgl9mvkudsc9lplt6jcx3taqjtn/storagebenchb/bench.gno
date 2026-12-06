// Package storagebench measures how many storage bytes one stored notice
// costs under different layouts. Each Add* stores one notice of the same
// content; read STORAGE DELTA from the tx result.
package storagebenchb

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

type Notice struct {
	ID       uint64
	To       address
	From     string
	FromCode bool
	Kind     string
	Title    string
	Body     string
	Link     string
	Height   int64
	Time     int64
}

type Slim struct {
	From   string
	Kind   byte
	Title  string
	Body   string
	Link   string
	Height int64
}

var (
	treePtr   avl.Tree // *Notice
	treeVal   avl.Tree // Notice
	treeSlim  avl.Tree // Slim
	treeStr   avl.Tree // string
	slice     []Slim
	n         uint64
	from      = "gno.land/r/demo/questboard"
	title     = "Round 3 paid: 10 GNOT"
	link      = "/r/demo/arisan:c/1"
)

func key() string {
	n++
	s := strconv.FormatUint(n, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func AddPtr(cur realm) {
	k := key()
	treePtr.Set(k, &Notice{ID: n, To: cur.Previous().Address(), From: from, FromCode: true, Kind: "payment", Title: title, Link: link, Height: 1669804, Time: 1796564116})
}

func AddVal(cur realm) {
	k := key()
	treeVal.Set(k, Notice{ID: n, To: cur.Previous().Address(), From: from, FromCode: true, Kind: "payment", Title: title, Link: link, Height: 1669804, Time: 1796564116})
}

func AddSlim(cur realm) {
	treeSlim.Set(key(), Slim{From: from, Kind: 'p', Title: title, Link: link, Height: 1669804})
}

func AddStr(cur realm) {
	treeStr.Set(key(), "p\x001669804\x00"+from+"\x00"+title+"\x00\x00"+link)
}

func AddSlice(cur realm) {
	key()
	slice = append(slice, Slim{From: from, Kind: 'p', Title: title, Link: link, Height: 1669804})
}

func DelStr(cur realm, k string)  { treeStr.Remove(k) }
func DelSlim(cur realm, k string) { treeSlim.Remove(k) }

type box struct {
	items []Item
}

// Item is the candidate compact layout: no To (implied by the inbox), no
// Time (Height is enough), no FromCode (realm paths start with "gno.land/").
type Item struct {
	ID     uint64
	From   string
	Kind   string
	Title  string
	Body   string
	Link   string
	Height int64
}

var (
	boxes    avl.Tree // address -> *box
	strSlice []string
)

func AddInbox(cur realm) {
	key()
	a := cur.Previous().Address().String()
	var b *box
	if v := boxes.Get(a); v != nil {
		b = v.(*box)
	} else {
		b = &box{}
		boxes.Set(a, b)
	}
	b.items = append(b.items, Item{ID: n, From: from, Kind: "payment", Title: title, Link: link, Height: 1669804})
}

func DelInbox(cur realm) {
	b := boxes.Get(cur.Previous().Address().String()).(*box)
	b.items = b.items[1:]
}

func AddStrSlice(cur realm) {
	key()
	strSlice = append(strSlice, "p\x001669804\x00"+from+"\x00"+title+"\x00\x00"+link)
}
