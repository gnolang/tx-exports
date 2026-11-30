package hello1

import "gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"

// Deployed and graded in one transaction (addpkg + call).
func Greet(name string) string { return "Hello, " + name + "!" }

func Prove(cur realm) string { return journeyman.SubmitGreet(cross(cur), Greet) }
