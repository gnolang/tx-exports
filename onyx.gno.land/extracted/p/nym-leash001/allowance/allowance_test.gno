package allowance

import "testing"

const (
	day   = int64(86400)
	start = int64(1765000000)
)

func TestCheck(t *testing.T) {
	cases := []struct {
		name     string
		w        Window
		now      int64
		perTxCap int64
		amount   int64
		wantErr  error
		wantW    Window
	}{
		{"first spend", New(start), start + 10, 0, 40, nil, Window{start, 40}},
		{"exactly the cap", Window{start, 60}, start + 10, 0, 40, nil, Window{start, 100}},
		{"over the cap", Window{start, 61}, start + 10, 0, 40, ErrOverLimit, Window{start, 61}},
		{"zero amount", New(start), start, 0, 0, ErrInvalidAmount, New(start)},
		{"negative amount", Window{start, 50}, start, 0, -10, ErrInvalidAmount, Window{start, 50}},
		{"over tx cap", New(start), start, 25, 30, ErrOverTxCap, New(start)},
		{"at tx cap", New(start), start, 25, 25, nil, Window{start, 25}},
		{"window rolls and resets", Window{start, 100}, start + day, 0, 30, nil, Window{start + day, 30}},
		{"rolls several periods, aligned", Window{start, 100}, start + 3*day + 5, 0, 10, nil, Window{start + 3*day, 10}},
		{"last second of window does not roll", Window{start, 100}, start + day - 1, 0, 1, ErrOverLimit, Window{start, 100}},
	}
	for _, c := range cases {
		got, err := Check(c.w, c.now, day, 100, c.perTxCap, c.amount)
		if err != c.wantErr {
			t.Errorf("%s: err = %v, want %v", c.name, err, c.wantErr)
			continue
		}
		if got != c.wantW {
			t.Errorf("%s: window = %+v, want %+v", c.name, got, c.wantW)
		}
	}
}

func TestCheckInvalidConfig(t *testing.T) {
	if _, err := Check(New(start), start, 0, 100, 0, 1); err != ErrInvalidPeriod {
		t.Errorf("period 0: err = %v", err)
	}
	if _, err := Check(New(start), start, day, 0, 0, 1); err != ErrInvalidLimit {
		t.Errorf("limit 0: err = %v", err)
	}
}

func TestRemainingAndEnd(t *testing.T) {
	w := Window{start, 70}
	if got := Remaining(w, start+5, day, 100); got != 30 {
		t.Errorf("Remaining = %d, want 30", got)
	}
	if got := Remaining(w, start+day, day, 100); got != 100 {
		t.Errorf("Remaining after roll = %d, want 100", got)
	}
	if got := End(w, start+5, day); got != start+day {
		t.Errorf("End = %d, want %d", got, start+day)
	}
	if got := End(w, start+day+5, day); got != start+2*day {
		t.Errorf("End after roll = %d, want %d", got, start+2*day)
	}
}

func TestRollNeverGoesBack(t *testing.T) {
	w := Window{start, 10}
	if got := Roll(w, start-100, day); got != w {
		t.Errorf("Roll into the past = %+v, want %+v", got, w)
	}
}
