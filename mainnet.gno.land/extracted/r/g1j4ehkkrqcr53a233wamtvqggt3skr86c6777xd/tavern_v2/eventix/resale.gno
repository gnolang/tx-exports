// Local resale interface for the first event in the upstream Eventix realm.
package eventix

import "gno.land/p/nt/grc721/v0"

func ticketID(serial string) grc721.TokenID {
	if len(serial) < 1 || len(serial) > 9 || serial[0] == '0' {
		panic("invalid ticket serial")
	}
	for _, ch := range serial {
		if ch < '0' || ch > '9' {
			panic("invalid ticket serial")
		}
	}
	return grc721.TokenID("event_1_ticket_" + serial)
}

func OwnerOf(serial string) address {
	owner, err := tickets.OwnerOf(ticketID(serial))
	if err != nil {
		panic(err)
	}
	return owner
}

func TransferFrom(cur realm, from, to address, serial string) {
	if err := ticketLedger.CallerTeller().TransferFrom(0, cur, from, to, ticketID(serial)); err != nil {
		panic(err)
	}
}
