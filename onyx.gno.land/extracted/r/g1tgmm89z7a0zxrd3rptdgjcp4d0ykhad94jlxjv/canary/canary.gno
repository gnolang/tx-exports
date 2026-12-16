// Package canary keeps public checks over other realms' live state.
// A check is a function registered from another realm's code. Anyone can
// preview it for free with a read-only query, or run it in a transaction
// to record pass or fail at the current block height.
package canary

import (
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Result struct {
	Height int64
	OK     bool
	Msg    string
	Caller address
}

type entry struct {
	id      int
	name    string
	desc    string
	realm   string
	fn      func() (bool, string)
	results []Result
}

var (
	checks = avl.NewTree()
	count  int
)

func key(id int) string { return ufmt.Sprintf("%06d", id) }

func get(id int) *entry {
	v := checks.Get(key(id))
	if v == nil {
		panic(ufmt.Sprintf("no check %d", id))
	}
	return v.(*entry)
}

// Register adds a check. It must be called from a realm's code, so the
// check's source is readable at that realm's path.
func Register(cur realm, name, desc string, fn func() (bool, string)) int {
	prev := cur.Previous()
	if !prev.IsCode() {
		panic("register checks from a realm's code")
	}
	if fn == nil {
		panic("nil check")
	}
	count++
	checks.Set(key(count), &entry{id: count, name: name, desc: desc, realm: prev.PkgPath(), fn: fn})
	return count
}

func eval(e *entry) (ok bool, msg string) {
	defer func() {
		if r := recover(); r != nil {
			ok, msg = false, ufmt.Sprintf("check panicked: %v", r)
		}
	}()
	return e.fn()
}

// Preview runs a check without recording it.
func Preview(id int) string {
	ok, msg := eval(get(id))
	return verdict(ok) + ": " + msg
}

// Run runs a check and records the result at the current height.
func Run(cur realm, id int) string {
	e := get(id)
	ok, msg := eval(e)
	e.results = append(e.results, Result{Height: runtime.ChainHeight(), OK: ok, Msg: msg, Caller: cur.Previous().Address()})
	return verdict(ok) + ": " + msg
}

func verdict(ok bool) string {
	if ok {
		return "PASS"
	}
	return "FAIL"
}

func Render(path string) string {
	out := "# Canary\nPublic checks over other realms' live state.\n\n"
	checks.Iterate("", "", func(_ string, v any) bool {
		e := v.(*entry)
		out += ufmt.Sprintf("## %d. %s\n%s\n\nSource: [%s](%s$source)\n\n", e.id, e.name, e.desc, e.realm, e.realm[len("gno.land"):])
		if len(e.results) == 0 {
			out += "Not run yet.\n\n"
			return false
		}
		r := e.results[len(e.results)-1]
		out += ufmt.Sprintf("Last run: **%s** at block %d: %s\n\n", verdict(r.OK), r.Height, r.Msg)
		return false
	})
	return out
}
