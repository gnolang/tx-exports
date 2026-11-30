package thirdseat

// AssertEmptyDraft guards the first message in a bulk roster transaction.
// An intervening allocation must not change the seat numbers in the preview.
func AssertEmptyDraft(cur realm, id uint64) {
	b := lookup(id)
	b.admin(caller(cur))
	if b.status != "draft" || len(b.seats) != 0 {
		panic("bulk roster requires an empty draft")
	}
}
