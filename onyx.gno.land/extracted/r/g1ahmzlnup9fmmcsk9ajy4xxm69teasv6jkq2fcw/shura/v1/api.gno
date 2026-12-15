package shura

// Read API for apps. These are plain functions: any realm can call them in
// its Render without a transaction.
//
//	if shura.IsHidden("tavern", myPath, id) {
//	    out += shura.Notice("tavern", myPath, id)
//	}

// IsHidden reports whether the room has hidden an app's item.
func IsHidden(room, app, item string) bool {
	c := latestCase(room, app, item)
	return c != nil && c.Status.hides()
}

// CaseOf returns the ID of the latest case about an item, or 0.
func CaseOf(room, app, item string) int {
	c := latestCase(room, app, item)
	if c == nil {
		return 0
	}
	return c.ID
}

// Rules returns a room's rulebook, so apps can let reporters pick a rule.
func Rules(room string) []string {
	v := rooms.Get(room)
	if v == nil {
		return nil
	}
	return append([]string{}, v.(*Room).Rules...)
}

// StatusOf returns the latest case status for an item ("" if never reported).
func StatusOf(room, app, item string) string {
	c := latestCase(room, app, item)
	if c == nil {
		return ""
	}
	return c.Status.String()
}

// Notice is a one-line markdown notice an app can show in place of, or next
// to, an item under review. It links to the public case.
func Notice(room, app, item string) string {
	c := latestCase(room, app, item)
	if c == nil {
		return ""
	}
	link := "[case #" + c.idString() + "](" + caseURL(c.ID) + ")"
	switch c.Status {
	case StatusOpen:
		return "Under review by **" + room + "**: " + link
	case StatusHidden:
		return "Hidden by **" + room + "** after a vote: " + link + ". The author can appeal."
	case StatusAppealed:
		return "Hidden by **" + room + "**, appeal under review: " + link
	case StatusUpheld:
		return "Hidden by **" + room + "**, confirmed on appeal: " + link
	case StatusRestored:
		return "Restored on appeal: " + link
	}
	return "Reviewed and kept: " + link
}

func latestCase(room, app, item string) *Case {
	v := rooms.Get(room)
	if v == nil {
		return nil
	}
	id := v.(*Room).latest.Get(app + "|" + item)
	if id == nil {
		return nil
	}
	return mustCase(id.(int))
}
