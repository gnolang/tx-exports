package counter2b

var count int

func Increment(_ realm) int {
	count++
	return count
}

func GetCount(_ realm) int {
	return count
}

func Render(_ string) string {
	return "count: " + strconv.Itoa(count)
}
