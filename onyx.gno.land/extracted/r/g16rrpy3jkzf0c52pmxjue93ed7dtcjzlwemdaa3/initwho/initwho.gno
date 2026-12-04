// Package initwho is a Phase 1 spike: who is cur.Previous() inside init on an inert chain?
package initwho

import "strconv"

var deployer string

func init(cur realm) {
	p := cur.Previous()
	deployer = "addr=" + p.Address().String() + " pkgpath=" + p.PkgPath() + " IsUserCall=" + strconv.FormatBool(p.IsUserCall()) + " IsUser=" + strconv.FormatBool(p.IsUser())
}

func Deployer() string { return deployer }

func Render(_ string) string { return deployer }
