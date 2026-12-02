package counter2

var count int

func Increment() int {
	count++
	return count
}

func GetCount() int {
	return count
}
