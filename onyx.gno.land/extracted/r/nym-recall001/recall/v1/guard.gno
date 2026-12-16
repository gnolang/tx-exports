package recall

import "gno.land/p/nym-recall001/notice/v1"

// Guard panics if path has been recalled by its publisher. Call it at the top
// of any function that should not run on a recalled dependency.
//
// A malformed path also panics, so a typo cannot switch the guard off.
func Guard(path string) {
	GuardWith(path, notice.StopOnRecalled)
}

// GuardWith is Guard with a policy chosen by the caller.
func GuardWith(path string, policy notice.Policy) {
	if err := policy.Check(Get(path)); err != nil {
		panic("recall: " + err.Error())
	}
}

// Get returns the status in force on path. A path without notices is Active
// with Revision 0: that means nobody has warned about it, not that it is safe.
func Get(path string) notice.Status {
	mustParse(path)
	if e, _ := entries.Get(path).(*entry); e != nil {
		return e.latest()
	}
	return notice.Status{Path: path}
}

// History returns every notice ever issued on path, oldest first.
func History(path string) []notice.Status {
	mustParse(path)
	e, _ := entries.Get(path).(*entry)
	if e == nil {
		return nil
	}
	return append([]notice.Status{}, e.revisions...)
}

// Latest follows successors from path to the end of the chain and returns the
// status found there. Check its Level: the last package may itself be recalled.
//
// A successor can belong to another publisher, who then decides what comes
// after it. Treat the result as a suggestion for people, not as an address to
// send funds to.
func Latest(path string) notice.Status {
	s := Get(path)
	for hops := 0; s.Successor != "" && hops < maxHops; hops++ {
		s = Get(s.Successor)
	}
	return s
}
