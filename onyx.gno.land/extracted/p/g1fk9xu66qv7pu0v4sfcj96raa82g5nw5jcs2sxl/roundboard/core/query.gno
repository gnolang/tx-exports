package core

// DefaultLimit is how many records a list returns when the caller asks for
// none; MaxLimit caps a list so one page stays small.
const (
	DefaultLimit = 20
	MaxLimit     = 100
)

// Get returns a copy of one record.
func (b *Board) Get(id int64) (Record, bool) {
	rec, ok := b.record(id)
	if !ok {
		return Record{}, false
	}
	return *rec, true
}

// ListOpen returns one page of the open queue at height, newest first. A
// record whose lease has ended is in the queue too, whether or not Sweep
// has put it back yet, so the list agrees with Stats. offset is how many
// open records to skip, for the pages after the first.
func (b *Board) ListOpen(height int64, offset int, limit int) []Record {
	return b.list(func(r Record) bool {
		return r.Status == Open || (r.Status == Active && height > r.LeaseUntil)
	}, offset, limit)
}

// ListActive returns one page of the records being worked on at height,
// newest first. A lease that has already ended is not listed: it is in
// the open queue instead.
func (b *Board) ListActive(height int64, offset int, limit int) []Record {
	return b.list(func(r Record) bool { return r.Status == Active && height <= r.LeaseUntil }, offset, limit)
}

// ListFinished returns one page of the done and cancelled records, newest
// first.
func (b *Board) ListFinished(offset int, limit int) []Record {
	return b.list(func(r Record) bool { return r.Status == Done || r.Status == Cancelled }, offset, limit)
}

// list walks the records from the newest, skips the first offset that
// match keep, and returns the next limit of them. The result is always a
// fresh slice, never a view into the board's storage.
func (b *Board) list(keep func(Record) bool, offset int, limit int) []Record {
	offset = clampOffset(offset)
	limit = clampLimit(limit)
	out := make([]Record, 0, limit)
	skipped := 0
	for i := len(b.Records) - 1; i >= 0 && len(out) < limit; i-- {
		if !keep(b.Records[i]) {
			continue
		}
		if skipped < offset {
			skipped++
			continue
		}
		out = append(out, b.Records[i])
	}
	return out
}

// Stats summarises the board at height.
type Stats struct {
	Seats     int
	Open      int
	Active    int
	Done      int
	Cancelled int
	Bounces   int64
	// FinishBlocks is the mean number of blocks from posting to done, over
	// the done records; -1 when none is done.
	FinishBlocks int64
}

// Stats returns the summary at height. A lease that has already ended counts
// as open.
func (b *Board) Stats(height int64) Stats {
	var st Stats
	st.Seats = len(b.Seats)
	st.FinishBlocks = -1
	var total int64
	for _, r := range b.Records {
		switch {
		case r.Status == Open:
			st.Open++
		case r.Status == Active && height > r.LeaseUntil:
			st.Open++
		case r.Status == Active:
			st.Active++
		case r.Status == Done:
			st.Done++
			total += r.Closed - r.Posted
		case r.Status == Cancelled:
			st.Cancelled++
		}
		st.Bounces += r.Bounces
	}
	if st.Done > 0 {
		st.FinishBlocks = total / int64(st.Done)
	}
	return st
}

// SeatStat is one seat with its tally.
type SeatStat struct {
	Seat
	Tally
}

// SeatStats returns one row per seat, in order of registration.
func (b *Board) SeatStats() []SeatStat {
	out := make([]SeatStat, len(b.Seats))
	for i, s := range b.Seats {
		out[i].Seat = s
		out[i].Tally = b.Count[i]
	}
	return out
}

func clampLimit(limit int) int {
	if limit < 1 {
		return DefaultLimit
	}
	if limit > MaxLimit {
		return MaxLimit
	}
	return limit
}

func clampOffset(offset int) int {
	if offset < 0 {
		return 0
	}
	return offset
}
