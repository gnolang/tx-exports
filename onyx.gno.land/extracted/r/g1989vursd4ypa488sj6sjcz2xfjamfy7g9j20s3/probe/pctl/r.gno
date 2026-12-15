package pctl

var n int

func Add(cur realm) int { n++; return n }

func Render(string) string { return "control" }
