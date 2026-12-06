// Package hello is my first realm on gno.land. Calling Hello proves to
// MeQuest that I deployed a realm under my own address (quest #12).
package hello

import "gno.land/r/g1hwcp3aah5ehwq7zvz74c4x5nzewtgz2qmwjj0l/mequest"

var calls int

// Hello reports this realm to MeQuest. Call it once from your own wallet.
func Hello(cur realm) {
	calls++
	mequest.ProveRealm(cross(cur), 12)
}

func Render(_ string) string {
	return "# Hello from my first realm\n\nThis realm proves to MeQuest that its owner deploys real code on gno.land.\n"
}
