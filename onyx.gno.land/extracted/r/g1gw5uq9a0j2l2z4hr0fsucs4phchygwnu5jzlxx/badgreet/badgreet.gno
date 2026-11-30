package badgreet

import "gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"

// Deliberately wrong: shows how a failure is recorded.
func Greet(name string) string { return "hello " + name }

func Prove(cur realm) string { return journeyman.SubmitGreet(cross(cur), Greet) }
