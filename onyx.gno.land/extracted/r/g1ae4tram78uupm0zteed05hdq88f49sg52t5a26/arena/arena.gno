package arena

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// Strategy: cooperate = true.
type Strategy interface {
	Move(mine, theirs []bool) bool
}

var (
	strategies avl.Tree // name -> Strategy (interface value owned by another realm)
	fns        avl.Tree // name -> func(mine, theirs []bool) bool
	scores     avl.Tree // "a|b" -> string
	plays      int
)

func Register(cur realm, name string, s Strategy) {
	strategies.Set(name, s)
}

func RegisterFn(cur realm, name string, f func(mine, theirs []bool) bool) {
	fns.Set(name, f)
}

func payoff(a, b bool) (int, int) {
	switch {
	case a && b:
		return 3, 3
	case a && !b:
		return 0, 5
	case !a && b:
		return 5, 0
	}
	return 1, 1
}

func safeMove(s Strategy, mine, theirs []bool) (res bool, err string) {
	defer func() {
		if r := recover(); r != nil {
			err = "panic recovered"
			res = false
		}
	}()
	return s.Move(mine, theirs), ""
}

func get(name string) Strategy {
	v := strategies.Get(name)
	if v == nil {
		panic("unknown strategy " + name)
	}
	return v.(Strategy)
}

func getFn(name string) func(mine, theirs []bool) bool {
	v := fns.Get(name)
	if v == nil {
		panic("unknown fn " + name)
	}
	return v.(func(mine, theirs []bool) bool)
}

func Play(cur realm, a, b string, rounds int) string {
	sa, sb := get(a), get(b)
	var ha, hb []bool
	var pa, pb, errs int
	for i := 0; i < rounds; i++ {
		ma, ea := safeMove(sa, ha, hb)
		mb, eb := safeMove(sb, hb, ha)
		if ea != "" {
			errs++
		}
		if eb != "" {
			errs++
		}
		ha = append(ha, ma)
		hb = append(hb, mb)
		x, y := payoff(ma, mb)
		pa += x
		pb += y
	}
	plays++
	res := a + "=" + strconv.Itoa(pa) + " " + b + "=" + strconv.Itoa(pb) + " recovered=" + strconv.Itoa(errs)
	scores.Set(a+"|"+b, res)
	return res
}

func PlayFn(cur realm, a, b string, rounds int) string {
	fa, fb := getFn(a), getFn(b)
	var ha, hb []bool
	var pa, pb int
	for i := 0; i < rounds; i++ {
		ma := fa(ha, hb)
		mb := fb(hb, ha)
		ha = append(ha, ma)
		hb = append(hb, mb)
		x, y := payoff(ma, mb)
		pa += x
		pb += y
	}
	plays++
	res := a + "=" + strconv.Itoa(pa) + " " + b + "=" + strconv.Itoa(pb)
	scores.Set(a+"|"+b, res)
	return res
}

func Render(_ string) string {
	out := "# arena\n\nplays: " + strconv.Itoa(plays) + "\n\n"
	strategies.Iterate("", "", func(k string, v interface{}) bool { out += "- strategy " + k + "\n"; return false })
	fns.Iterate("", "", func(k string, v interface{}) bool { out += "- fn " + k + "\n"; return false })
	scores.Iterate("", "", func(k string, v interface{}) bool { out += "- " + k + ": " + v.(string) + "\n"; return false })
	return out
}

func safeFnMove(f func(mine, theirs []bool) bool, mine, theirs []bool) (res bool, err string) {
	defer func() {
		if r := recover(); r != nil {
			err = "panic recovered"
			res = false
		}
	}()
	return f(mine, theirs), ""
}

// PlayFnSafe: like PlayFn but each call is wrapped in recover().
func PlayFnSafe(cur realm, a, b string, rounds int) string {
	fa, fb := getFn(a), getFn(b)
	var ha, hb []bool
	var pa, pb, errs int
	for i := 0; i < rounds; i++ {
		ma, ea := safeFnMove(fa, ha, hb)
		mb, eb := safeFnMove(fb, hb, ha)
		if ea != "" {
			errs++
		}
		if eb != "" {
			errs++
		}
		ha = append(ha, ma)
		hb = append(hb, mb)
		x, y := payoff(ma, mb)
		pa += x
		pb += y
	}
	plays++
	res := a + "=" + strconv.Itoa(pa) + " " + b + "=" + strconv.Itoa(pb) + " recovered=" + strconv.Itoa(errs)
	scores.Set(a+"|"+b, res)
	return res
}

// Local control: a Strategy living in the arena realm itself that panics.
type SelfPanicker struct{}

func (SelfPanicker) Move(mine, theirs []bool) bool {
	if len(mine) >= 2 {
		panic("self-boom")
	}
	return true
}

func RegisterSelfPanicker(cur realm) { strategies.Set("selfpanicker", SelfPanicker{}) }
