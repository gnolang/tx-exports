// Fixed-supply Eventix resale demo. One ticket for event 1 is issued at activation.
package eventix

import "gno.land/p/nt/grc721/v0"

var tickets *grc721.Token
var ticketLedger *grc721.PrivateLedger

func init(cur realm) {
	tickets, ticketLedger = grc721.NewToken("Tavern Eventix Demo Ticket", "EVTIX", 0, cur)
	if err := ticketLedger.Mint("g1xw88mdn6yhze4kn8qa6vppjzchmd0n873fmvsv", ticketID("1")); err != nil {
		panic(err)
	}
}

func Render(_ string) string {
	return "# Tavern Eventix Demo\n\nEvent 1, ticket 1. Current owner: " + OwnerOf("1").String()
}
