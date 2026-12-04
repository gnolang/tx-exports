// Package whoami is a Phase 1 spike: does cur.Previous().PkgPath() reveal the
// namespace (deployer address) of a calling realm?
package whoami

import "strings"

var seen []string

// Hello records and returns the caller's pkgpath and address.
func Hello(cur realm) string {
	p := cur.Previous()
	s := "pkgpath=" + p.PkgPath() + " addr=" + p.Address().String()
	seen = append(seen, s)
	return s
}

func Render(_ string) string {
	return strings.Join(seen, "\n\n")
}
