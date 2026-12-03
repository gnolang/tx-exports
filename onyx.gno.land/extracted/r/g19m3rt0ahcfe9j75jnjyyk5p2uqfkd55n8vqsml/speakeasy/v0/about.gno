package speakeasy

import "strconv"

// Keys says where this deployment's proving keys came from. The verifying
// keys are fixed in this realm's code, so this stays true for the life of
// the deployment: a vault with other keys is a new deployment.
// `speakeasy deploy -keys-note` sets it.
const Keys = "from a multi-party setup ceremony held on 2026-12-02: 3 contributors, each on their own device, on top of the Perpetual Powers of Tau phase 1, sealed with drand quicknet round 34484578. The keys are sound if any one contributor discarded their secret; anyone can check the published transcript. A testnet ceremony: a mainnet deployment gets its own."

// Notice is this deployment's status line. `speakeasy deploy -notice` sets it.
const Notice = "A prototype, not audited at the time of deployment. Not for real funds."

// bpsLabel formats basis points as a percentage ("0.25%").
func bpsLabel(bps int64) string {
	s := strconv.FormatInt(bps/100, 10)
	if r := bps % 100; r != 0 {
		f := strconv.FormatInt(r+100, 10)[1:]
		if f[1] == '0' {
			f = f[:1]
		}
		s += "." + f
	}
	return s + "%"
}

// about is the fixed description of this deployment shown by Render.
func about() string {
	fee := "none."
	if ProtocolFeeBps > 0 {
		fee = bpsLabel(ProtocolFeeBps) + " of value leaving the vault (withdrawals, and the relayer's own fee), paid to the project treasury `" + Treasury + "`. Deposits pay nothing. Fixed at deploy."
	}
	asp := "none."
	if ASP != "" {
		asp = "`" + ASP + "`. Withdrawals prove their deposit is in its published set; a depositor it excludes can always take that deposit back publicly (Ragequit)."
	}
	return "## This deployment\n\n" +
		"- **No owner.** No admin, pause, upgrade or withdrawal key. Funds leave only with a valid zero knowledge proof.\n" +
		"- **Protocol fee:** " + fee + "\n" +
		"- **Association-set provider:** " + asp + "\n" +
		"- **Proving keys:** " + Keys + "\n" +
		"- **Status:** " + Notice + "\n" +
		"- **Privacy limits:** deposits are public. Timing, unusual amounts and a small number of users can link a deposit to a withdrawal. Nodes and relayers see IP addresses; use Tor to hide yours.\n"
}
