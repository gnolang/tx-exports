package issuer

import "chain/runtime/unsafe"

var administrator = unsafe.OriginCaller()
var licenses = make(map[address]bool)

func Administrator() address {
	return administrator
}

func Active(buyer address) bool {
	return licenses[buyer]
}

func Grant(cur realm, buyer address) {
	requireAdministrator(cur)
	if !buyer.IsValid() {
		panic("invalid buyer address")
	}
	licenses[buyer] = true
}

func Revoke(cur realm, buyer address) {
	requireAdministrator(cur)
	delete(licenses, buyer)
}

func requireAdministrator(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != administrator {
		panic("issuer administrator required")
	}
}
