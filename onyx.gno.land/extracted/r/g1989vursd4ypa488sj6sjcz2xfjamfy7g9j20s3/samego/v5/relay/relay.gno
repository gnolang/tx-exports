// Package relay is the realm in the middle for one Same Go experiment. Its
// Visit calls Same Go's Visit, so Same Go sees two different addresses: this
// realm as the caller (cur.Previous()), and you as the signer (OriginCaller).
package relay

import (
	"chain/runtime/unsafe"
	"strings"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v5"
)

// Visit calls Same Go's Visit from this realm.
func Visit(cur realm) string {
	return samego.Visit(cross(cur))
}

func Render(path string) string {
	self := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/r/")
	home := strings.TrimSuffix(self, "/relay")
	return "# Same Go relay\n\n" +
		"This realm does one thing: its [Visit](/r/" + self + "$help&func=Visit) calls [Same Go](/r/" + home + ")'s Visit. " +
		"In Go, a function never knows who called it. In Gno, Same Go sees this realm's address as its caller, " +
		"and your address as the signer of the transaction, and its page shows both.\n\n" +
		"This realm's address: `" + unsafe.CurrentRealm().Address().String() + "`\n"
}
