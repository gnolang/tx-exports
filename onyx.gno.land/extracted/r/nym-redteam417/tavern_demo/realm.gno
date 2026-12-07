package tavern_demo

import "strconv"

var counter int

func Increment(_ realm) int {
counter++
return counter
}

func Render(path string) string {
return "# Tavern Sandbox\n\nCount: " + strconv.Itoa(counter)
}
