package testinitonly

var counter int64

func init(cur realm) {
	counter = 42
}

func GetCounter() int64 {
	return counter
}

func Render(path string) string {
	return "init only"
}
