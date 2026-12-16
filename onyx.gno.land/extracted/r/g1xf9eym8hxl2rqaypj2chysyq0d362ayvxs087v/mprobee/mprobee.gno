// Package mprobee is a throwaway probe: coins, trees and a picture in the page.
package mprobee

import (
	"chain"
	"chain/banker"
	"encoding/base64"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

var names = avl.NewTree()

func Add(cur realm, name string) {
	names.Set(name, cur.Previous().Address())
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), cur.Previous().Address(), chain.Coins{chain.NewCoin("ugnot", 1)})
}

func Render(path string) string {
	svg := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#8a63d2"/></svg>`
	out := "# Probe e\n\n![Square](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n\n[Watch](https://www.youtube.com/watch?v=aqz-KE-bpKQ)\n\n"
	names.Iterate("", "", func(k string, _ any) bool {
		out += "- " + sanitize.InlineText(k) + "\n"
		return false
	})
	return out
}
