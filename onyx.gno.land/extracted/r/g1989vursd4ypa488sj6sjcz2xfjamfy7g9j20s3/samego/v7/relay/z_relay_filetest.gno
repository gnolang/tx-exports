// PKGPATH: gno.land/r/demo/main

package main

import (
	"chain"
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v7"
	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v7/relay"
)

func main(cur realm) {
	user := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(user))
	relayAddr := chain.PackageAddress("gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v7/relay")
	println(relay.Visit(cross(cur)) == "recorded: caller "+relayAddr.String())
	println(samego.LastVisit() == "caller "+relayAddr.String()+", signer "+user.String())
}

// Output:
// true
// true
