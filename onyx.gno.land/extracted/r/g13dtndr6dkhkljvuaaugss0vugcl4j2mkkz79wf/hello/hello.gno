package hello

import "strconv"

var n int

func Inc(cur realm) { n++ }

func Render(string) string { return strconv.Itoa(n) }
