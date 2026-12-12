package behalf

import (
	"chain/runtime/unsafe"

	gnotif "gno.land/r/nym-gfanton001/gnotif/v1"
)

const (
	notifEvent = "ApprovalRequested"
	notifTitle = "Approval needed"
	notifBody  = "{amount} ugnot to {payee} (grant {grant})"
	// One escaped path segment per value: paymentIds inside {task} may hold
	// '&' or '=', so the link must not be a query string.
	notifLink = "/a/{grant}/{task}"
)

var (
	// deployer is the package creator: init runs with OriginCaller = creator,
	// also when a parked package is enabled by someone else.
	deployer address
	// notif must never leave this file: whoever holds it plus our gnotif
	// identity can rewrite our triggers.
	notif *gnotif.Handle
)

func init() {
	deployer = unsafe.OriginCaller()
}

// EnableNotifications declares the gnotif triggers for ApprovalRequested: one
// for the root grant's owner and one for its approver, each opted into with
// the subscriber's address. Only the deployer, signing directly with its own
// key, may call it; gnotif also requires that key to own the namespace. A
// repeat call keeps the handle and the trigger ids. Returns the ids,
// "owner,approver".
func EnableNotifications(cur realm) string {
	if !isMasterUser(cur, deployer) {
		panic("only the deployer, signing directly with its own key")
	}
	me := cur.Sub(gnotif.Subpath)
	if notif == nil {
		notif = gnotif.Open(cross(me))
	}
	o := notif.Set(cross(me), "approval_owner", approvalTrigger("owner"))
	a := notif.Set(cross(me), "approval_approver", approvalTrigger("approver"))
	return o + "," + a
}

// approvalTrigger's param must stay an attribute of ApprovalRequested.
func approvalTrigger(param string) gnotif.Trigger {
	return gnotif.Trigger{Event: notifEvent, Param: param, Title: notifTitle, Body: notifBody, Link: notifLink}
}
