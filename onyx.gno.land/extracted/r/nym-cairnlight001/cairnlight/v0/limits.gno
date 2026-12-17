package cairnlight

import "chain/runtime"

// rateCheck allows an address at most max calls of one kind per rateWindow
// blocks, and panics on the next. It is a speed bump, not a defence: an
// attacker with many addresses is not slowed by it. It exists so that one
// account cannot fill the registry in a few blocks.
func rateCheck(a address, kind string, max int) {
	now := runtime.ChainHeight()
	key := a.String() + "/" + kind
	var st *rateState
	if v := rates.Get(key); v != nil {
		st = v.(*rateState)
	} else {
		st = &rateState{windowStart: now}
		rates.Set(key, st)
	}
	if now-st.windowStart >= rateWindow {
		st.windowStart = now
		st.count = 0
	}
	if st.count >= max {
		panic(fail("too many " + kind + " calls; try again in a few minutes"))
	}
	st.count++
}
