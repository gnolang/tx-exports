package mintest5

var count int

func Inc() int {
	count++
	return count
}

func Get() int {
	return count
}

func Render(_ string) string {
	return "count"
}
