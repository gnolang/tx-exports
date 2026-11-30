package deadline_target

import "strconv"

var fee = 250

func SetFee(cur realm, expected, next int) {
	if cur.Previous().PkgPath() != "gno.land/r/g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0/deadline_spec" { panic("atomic spec realm required") }
	if fee != expected { panic("stale expected fee") }
	fee = next
}

func Fee() int { return fee }

func Render(_ string) string { return "Fee: " + strconv.Itoa(fee) }
