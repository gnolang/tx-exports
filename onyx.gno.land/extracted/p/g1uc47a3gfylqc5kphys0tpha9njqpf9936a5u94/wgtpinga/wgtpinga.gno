// Package wgtpinga is a deploy probe (realm value, IsCurrent).
package wgtpinga

func Cur(rlm realm) bool { return rlm.IsCurrent() }
