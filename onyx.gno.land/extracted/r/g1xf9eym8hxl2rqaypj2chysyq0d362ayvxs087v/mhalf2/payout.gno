package mhalf2



// due is what a cat can withdraw right now: its prize and deposit when the
// hackathon ended well, or everything it paid when it didn't.
func (c *cat) due(h *hack) int64 { panic("stub") }

// Claim sends a cat's money to its owner. Each cat is paid on its own, so one
// wallet that can't receive coins never blocks the rest. Anyone may call it.
func Claim(cur realm, catID int) int64 { panic("stub") }

// RefundSponsor returns a contribution when the hackathon was cancelled.
func RefundSponsor(cur realm, hackID, sponsorID int) { panic("stub") }

// --- house ---

func mustAdmin(who address, user bool) { panic("stub") }

// SetFee changes the house share for hackathons created from now on.
func SetFee(cur realm, bps int64) { panic("stub") }

// WithdrawFee sends the house share of one finished hackathon to the admin.
func WithdrawFee(cur realm, hackID int) { panic("stub") }

// House returns the address that runs the house.
func House() address { return admin }

// SetAdmin hands the house over to another address.
func SetAdmin(cur realm, to address) { panic("stub") }

// Hiding covers a text that shouldn't be on a page. It can't change votes,
// winners or money. The video of a hidden project is still listed, marked as
// hidden, so judges can always watch what they are voting on. There is no way
// to remove a project: that would let the house choose who is left to win.

func HideHack(cur realm, hackID int, hidden bool) { panic("stub") }

func HideProject(cur realm, hackID, projectID int, hidden bool) { panic("stub") }

func HideSponsor(cur realm, hackID, sponsorID int, hidden bool) { panic("stub") }

func HideNote(cur realm, hackID, projectID, round, seat int, hidden bool) { panic("stub") }
