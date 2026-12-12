package ctr

var count int

func Inc(cur realm) int {
	count++
	return count
}
