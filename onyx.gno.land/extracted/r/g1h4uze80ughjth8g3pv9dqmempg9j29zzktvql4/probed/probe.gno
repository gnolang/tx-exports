package probed

import "gno.land/p/nt/ownable/v0"

var admin *ownable.Ownable

func init(cur realm) {
	admin = ownable.NewWithAddress(cur.Address())
}

func Render(path string) string {
	return "probe d: ownable " + admin.Owner().String()
}
