package atomic_spec

import (
	"strconv"
	"gno.land/r/g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0/atomic_target"
)

var revision = 1

func Ratify(cur realm, expectedRevision, expectedFee, nextFee int, cancel bool) {
	if cur.Previous().Address().String() != "g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0" { panic("proof signer required") }
	if revision != expectedRevision { panic("stale expected revision") }
	revision++
	atomic_target.SetFee(cross(cur), expectedFee, nextFee)
	if revision != expectedRevision+1 || atomic_target.Fee() != nextFee { panic("fixture did not observe both writes") }
	if cancel { panic("atomicity fixture: both writes observed; deliberate rollback") }
}

func Render(_ string) string { return "Spec revision: " + strconv.Itoa(revision) }
