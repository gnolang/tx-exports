package inertprobe

var n int

func Bump(cur realm) int { n++; return n }

func Render(path string) string { return "probe ok" }
