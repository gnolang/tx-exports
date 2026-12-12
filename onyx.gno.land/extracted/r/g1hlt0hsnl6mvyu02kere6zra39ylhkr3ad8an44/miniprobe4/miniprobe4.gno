package miniprobe4

var count int

func Inc(cur realm) int {
	count++
	return count
}

func Count() int { return count }

func Render(path string) string {
	return "# Mini Probe 4\n\nCount works.\n"
}
