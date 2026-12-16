package imprest

// The ledger keeps payment lines in pages of rowsPerPage, each page one
// stored object holding its lines as plain values. A new line grows the
// newest page by its own bytes, where a tree entry per line would add a node
// object, a pointer object and a second index each time.
//
// Measured with gno v1.8.1 filetests: a line in a page costs about 990 bytes
// of storage, against 5,606 bytes as an entry in two trees. At 100 ugnot per
// byte that is the difference between 0.1 and 0.56 GNOT held for each
// payment, and the chain counts that deposit against the card's daily float.

const rowsPerPage = 16

type ledgerPage struct {
	Rows []Payment
}

// appendPayment adds the next line. p.Seq must be b.NextPay.
func appendPayment(b *Book, p Payment) {
	k := pad((p.Seq - 1) / rowsPerPage)
	var pg *ledgerPage
	if v := b.Ledger.Get(k); v != nil {
		pg = v.(*ledgerPage)
	} else {
		pg = &ledgerPage{}
		b.Ledger.Set(k, pg)
	}
	pg.Rows = append(pg.Rows, p)
	if !b.Days.Has(p.Day) {
		b.Days.Set(p.Day, p.Seq)
	}
}

// paymentAt returns line seq, or nil.
func paymentAt(b *Book, seq int) *Payment {
	if seq < 1 || seq > b.NextPay {
		return nil
	}
	v := b.Ledger.Get(pad((seq - 1) / rowsPerPage))
	if v == nil {
		return nil
	}
	pg := v.(*ledgerPage)
	i := (seq - 1) % rowsPerPage
	if i >= len(pg.Rows) {
		return nil
	}
	return &pg.Rows[i]
}

// newestFirst walks the lines from seq from down to the first; fn returns
// true to stop.
func newestFirst(b *Book, from int, fn func(p *Payment) bool) {
	for s := from; s >= 1; s-- {
		if p := paymentAt(b, s); p != nil && fn(p) {
			return
		}
	}
}

// eachOnDay walks one UTC day's lines in order. Lines are numbered in block
// order, so a day is a run of numbers starting at the one Days records.
func eachOnDay(b *Book, day string, fn func(p *Payment) bool) {
	v := b.Days.Get(day)
	if v == nil {
		return
	}
	for s := v.(int); s <= b.NextPay; s++ {
		p := paymentAt(b, s)
		if p == nil || p.Day != day {
			return
		}
		if fn(p) {
			return
		}
	}
}
