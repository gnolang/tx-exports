package testmap

var items map[int64]string

func init(cur realm) {
	items = make(map[int64]string)
	items[1] = "one"
}

func GetItem(id int64) string {
	return items[id]
}

func Render(path string) string {
	return "map test"
}
