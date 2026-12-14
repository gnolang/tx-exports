package probe

import (
	"chain"
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

type Thing struct {
	Name  string
	ID    int
	Holds []*Thing
}

var (
	house address
	tree  = avl.NewTree()
	ring  = map[string]*Thing{}
	shelf []*Thing
	hook  *Thing
)

func init(cur realm) { house = cur.Previous().Address() }

func Hang(cur realm, token string) {
	if cur.Previous().Address() != house {
		panic("not the house")
	}
	x := &Thing{Name: "x", ID: 1}
	y := &Thing{Name: "y", ID: 2, Holds: []*Thing{x}}
	hook = y
	tree.Set(token, x)
	ring[token] = x
	shelf = append(shelf, x)
	chain.Emit("Hang", "token", token, "height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

func Cut(cur realm) {
	hook.Holds[0] = nil
}

func Render(path string) string {
	day := time.Now().Unix() / 86400
	return "![p](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte("<svg/>")) + ") " + strings.ToUpper(path) + strconv.FormatInt(day, 10)
}
