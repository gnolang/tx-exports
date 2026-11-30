package deadline_spec

import (
	"strconv"
	"chain/runtime"
	"gno.land/r/g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0/deadline_target"
)

var revision = 1

func Ratify(cur realm, expectedRevision, expectedFee, nextFee int, validThrough int64) {
	if cur.Previous().Address().String() != "g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0" { panic("proof signer required") }
	if revision != expectedRevision { panic("stale expected revision") }
	revision++
	deadline_target.SetFee(cross(cur), expectedFee, nextFee)
	if revision != expectedRevision+1 || deadline_target.Fee() != nextFee { panic("fixture did not observe both writes") }
	if runtime.ChainHeight() > validThrough { panic("atomicity fixture: both writes observed; deadline expired") }
}

func Render(_ string) string { return "Spec revision: " + strconv.Itoa(revision) }
