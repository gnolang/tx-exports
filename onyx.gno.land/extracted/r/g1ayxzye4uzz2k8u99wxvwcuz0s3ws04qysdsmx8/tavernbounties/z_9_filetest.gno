// PKGPATH: gno.land/r/demo/tavernbounties/main

package main

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties"
)

func main(cur realm) {
	poster := chain.PackageAddress("gno.land/r/demo/tavernbounties/main")
	realmAddr := chain.PackageAddress("gno.land/r/g1ayxzye4uzz2k8u99wxvwcuz0s3ws04qysdsmx8/tavernbounties")

	testing.IssueCoins(poster, chain.Coins{{Denom: "ugnot", Amount: 100000}})
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(poster, realmAddr, chain.Coins{{Denom: "ugnot", Amount: 1000}})
	id := tavernbounties.PostBounty(cross(cur), "Render me", "Visible on the board.", 1000, 100)

	board := tavernbounties.Render("/")
	println("board has title:", strings.Contains(board, "Tavern Bounties"))
	println("board lists bounty:", strings.Contains(board, "Render me"))
	println("board shows reward:", strings.Contains(board, "1000 ugnot"))
	println("board shows status:", strings.Contains(board, "open"))

	detail := tavernbounties.Render("/bounty/1")
	println("detail shows title:", strings.Contains(detail, "Render me"))
	// The description is escaped for markdown, so check the text without
	// the trailing period (which renders as "\.").
	println("detail shows description:", strings.Contains(detail, "Visible on the board"))

	help := tavernbounties.Render("/help")
	println("help mentions timeout:", strings.Contains(help, "Timeout"))

	missing := tavernbounties.Render("/bounty/999")
	println("missing bounty says not found:", strings.Contains(missing, "Not found"))

	println("posted id:", id)
}

// Output:
// board has title: true
// board lists bounty: true
// board shows reward: true
// board shows status: true
// detail shows title: true
// detail shows description: true
// help mentions timeout: true
// missing bounty says not found: true
// posted id: 1
