package miniprobe3

var count int

func init(cur realm) {}

func Inc(cur realm) int {
	count++
	return count
}

func Count() int { return count }

func Render(path string) string {
	return "# Mini Probe\n\nCount works.\n"
}
