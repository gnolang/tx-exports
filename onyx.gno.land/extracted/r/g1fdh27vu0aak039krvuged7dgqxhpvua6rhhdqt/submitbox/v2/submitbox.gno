// Package submitbox is a hackathon submission box built on Receipt Tavern.
//
// It takes a receipt only if the receipt was recorded before its event's
// deadline. It does not judge that itself: it asks the receipts realm with
// Status(id), the same verdict the receipt page shows. It keeps the receipt
// number, never the file.
//
// Rules:
//   - Only the address that recorded receipt #id can submit it.
//   - The event must have a deadline, and the receipt must be before it.
//   - Submitting again for the same event replaces your earlier submission.
//     The latest one counts, as long as it was also before the deadline.
package submitbox

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
	receipts "gno.land/r/g1fdh27vu0aak039krvuged7dgqxhpvua6rhhdqt/receipts/v6"
)

// receiptsPath is the realm this box reads. It must match the import above.
const receiptsPath = "gno.land/r/g1fdh27vu0aak039krvuged7dgqxhpvua6rhhdqt/receipts/v6"

// Entry is one filer's current submission for one event.
type Entry struct {
	ReceiptID int
	Filer     address
	Title     string
	Height    int64 // block the receipt was recorded in
	Replaced  int   // the receipt this one replaced, 0 for a first submission
}

var (
	boxes  avl.Tree // event -> *avl.Tree (filer address -> *Entry)
	events int
)

// Submit hands in receipt #id for its event.
func Submit(cur realm, id int) {
	caller := cur.Previous().Address()
	event, title, _, _, filer, height, _, ok := receipts.Get(id)
	if !ok {
		panic("receipt #" + strconv.Itoa(id) + " does not exist")
	}
	if filer != caller {
		panic("only " + filer.String() + ", who recorded receipt #" + strconv.Itoa(id) + ", can submit it")
	}
	switch receipts.Status(id) {
	case receipts.StatusBeforeClose:
	case receipts.StatusAfterClose:
		panic("receipt #" + strconv.Itoa(id) + " was recorded after " + event + " closed")
	default:
		panic(event + " has no deadline, so this box cannot tell on-time from late")
	}

	box := boxFor(event)
	e := &Entry{ReceiptID: id, Filer: filer, Title: title, Height: height}
	if old, ok := box.Get(filer.String()).(*Entry); ok {
		if old.ReceiptID == id {
			panic("receipt #" + strconv.Itoa(id) + " is already your submission for " + event)
		}
		e.Replaced = old.ReceiptID
	}
	box.Set(filer.String(), e)
}

// Submitted returns the receipt a filer currently has in the box for an event.
func Submitted(event string, filer address) (receiptID int, ok bool) {
	box, found := boxes.Get(event).(*avl.Tree)
	if !found {
		return 0, false
	}
	e, found := box.Get(filer.String()).(*Entry)
	if !found {
		return 0, false
	}
	return e.ReceiptID, true
}

// Count returns how many filers have a submission for an event.
func Count(event string) int {
	box, found := boxes.Get(event).(*avl.Tree)
	if !found {
		return 0
	}
	return box.Size()
}

func boxFor(event string) *avl.Tree {
	if box, ok := boxes.Get(event).(*avl.Tree); ok {
		return box
	}
	box := &avl.Tree{}
	boxes.Set(event, box)
	events++
	return box
}
