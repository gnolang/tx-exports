package bouncer

import "strconv"

// Render returns a safe static summary for gnoweb. User supplied policy and
// request text is intentionally not rendered here.
func Render(path string) string {
	return "# BOUNCER\n\n" +
		"Don't trust the transaction. Verify the rules.\n\n" +
		"BOUNCER is a reusable on-chain transaction policy engine for Gno applications. " +
		"Integrated applications request authorization, receive ALLOW, BLOCK, or REQUIRE_APPROVAL, " +
		"and execute only when the decision allows it.\n\n" +
		"- Accounts: " + strconv.Itoa(int(statAccounts)) + "\n" +
		"- Policies: " + strconv.Itoa(int(statPolicies)) + "\n" +
		"- Active policies: " + strconv.Itoa(int(statActivePolicies)) + "\n" +
		"- Authorization requests: " + strconv.Itoa(int(statRequests)) + "\n" +
		"- Blocked requests: " + strconv.Itoa(int(statBlocked)) + "\n" +
		"- Pending approvals: " + strconv.Itoa(int(statPending)) + "\n" +
		"- Executed requests: " + strconv.Itoa(int(statExecuted)) + "\n\n" +
		"BOUNCER protects only applications that integrate and enforce its decisions."
}
