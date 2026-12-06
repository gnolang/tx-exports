package hvprobe

var count int64

func Ping(cur realm) int64 {
	count++
	return count
}

func Count() int64 {
	return count
}
