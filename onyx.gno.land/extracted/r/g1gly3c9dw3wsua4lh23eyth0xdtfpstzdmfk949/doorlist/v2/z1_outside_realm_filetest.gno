// PKGPATH: gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/outside
package outside

// Another realm uses Doorlist the way a consumer would: it creates an event,
// takes a free ticket, reads the ticket through the GRC721 view, and tries
// every GRC721 write the view offers. All of them are refused.

import (
	"gno.land/p/nt/grc721/v0"
	doorlist "gno.land/r/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/doorlist/v2"
)

func main(cur realm) {
	id := doorlist.CreateEvent(cross(cur), "Outside test", "", "2010-06-01T18:00:00Z", 60, 5, 0, 1, 0, 0, "")
	tid := doorlist.GetTicket(cross(cur), id)
	me := cur.Address()

	owner, _ := doorlist.Token().OwnerOf(grc721.TokenID(tid))
	println("ticket", tid, "held by this realm:", owner == me)
	println("transfer:", doorlist.Token().TransferFrom(0, cur, me, "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj", grc721.TokenID(tid)))
	println("approve:", doorlist.Token().Approve(0, cur, "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj", grc721.TokenID(tid)))
	println("approve all:", doorlist.Token().SetApprovalForAll(0, cur, "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj", true))
	owner, _ = doorlist.Token().OwnerOf(grc721.TokenID(tid))
	println("still held by this realm:", owner == me)
	println("attended:", doorlist.HasAttended(id, me), "has ticket:", doorlist.HasTicket(id, me))
}

// Output:
// ticket 1-1 held by this realm: true
// transfer: teller is readonly
// approve: teller is readonly
// approve all: teller is readonly
// still held by this realm: true
// attended: false has ticket: true
