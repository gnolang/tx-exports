package miniprobe6

var count int

func init(cur realm) {
	count = 41
}

func Inc(cur realm) int {
	count++
	return count
}

func Count() int { return count }

func Render(path string) string {
	return "# Mini Probe 6\n\nCount works.\n"
}
