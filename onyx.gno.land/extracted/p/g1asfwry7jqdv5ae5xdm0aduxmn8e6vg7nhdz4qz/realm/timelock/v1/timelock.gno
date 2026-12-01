// Package timelock checks delayed execution and optional expiry.
package timelock

const maxTimestamp int64 = 1<<63 - 1

type Window struct {
	opens  int64
	closes int64
}

// Schedule uses an exclusive closing time. A zero lifetime has no expiry.
func Schedule(now, delay, lifetime int64) (Window, bool) {
	if now < 0 || delay < 0 || lifetime < 0 || delay > maxTimestamp-now {
		return Window{}, false
	}
	opens := now + delay
	if lifetime == 0 {
		return Window{opens: opens, closes: maxTimestamp}, true
	}
	if lifetime > maxTimestamp-opens {
		return Window{}, false
	}
	return Window{opens: opens, closes: opens + lifetime}, true
}

func (w Window) Ready(now int64) bool {
	return w.closes > w.opens && now >= w.opens && now < w.closes
}

func (w Window) Opens() int64 {
	return w.opens
}

func (w Window) Closes() int64 {
	return w.closes
}
