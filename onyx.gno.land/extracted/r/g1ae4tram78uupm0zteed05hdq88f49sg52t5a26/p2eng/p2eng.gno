package p2eng

import (
	"strconv"
	"strings"
)

var names []string
var fns []func(int) int
var Log string

func Store(cur realm, name string, f func(int) int) {
	names = append(names, name)
	fns = append(fns, f)
}

func try(f func(int) int, x int) (res string) {
	defer func() {
		if r := recover(); r != nil {
			res = "RECOVERED"
		}
	}()
	return "ok=" + strconv.Itoa(f(x))
}

// tx2: call every stored shape (or one by name) with input x (x==0 panics a/b/c/d; e panics on x==0 too after counting)
func Run(cur realm, name string, x int) string {
	var b strings.Builder
	for i, n := range names {
		if name != "" && name != n {
			continue
		}
		b.WriteString(n + ":" + try(fns[i], x) + ";")
	}
	Log = b.String()
	return Log
}

func Names() string { return strings.Join(names, ",") }
func Render(_ string) string { return "names=" + Names() + " log=" + Log }
