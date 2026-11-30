package tab

import "gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"

var tab int

func Inc() int { tab++; return tab }
func Get() int { return tab }

func Prove(cur realm) string { return journeyman.SubmitCounter(cross(cur), Inc, Get) }
