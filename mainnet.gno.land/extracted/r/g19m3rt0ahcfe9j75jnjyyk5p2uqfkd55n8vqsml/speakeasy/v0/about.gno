package speakeasy

import (
	"strconv"
	"strings"
)

// Keys says where this deployment's proving keys came from. The verifying
// keys are fixed in this realm's code, so this stays true for the life of
// the deployment: a vault with other keys is a new deployment.
// `speakeasy deploy -keys-note` sets it.
const Keys = "the testnet keys from a multi-party setup ceremony held on 2026-12-02 with 3 contributors, each on their own device, built on the Perpetual Powers of Tau phase 1 and sealed with drand quicknet round 34484578. They are sound if any one contributor discarded their secret. A production deployment will get a new ceremony with more contributors."

// Notice is this deployment's status line. `speakeasy deploy -notice` sets it.
const Notice = "A Gnome Tavern hackathon deployment, not audited. Deposits are capped at 10 GNOT per address and 1,000 GNOT in total."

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
		"- **Deposit limits:** " + limitsLine() + "\n" +
		"- **Association-set provider:** " + asp + "\n" +
		"- **Proving keys:** " + Keys + "\n" +
		"- **Status:** " + Notice + "\n" +
		"- **Privacy limits:** deposits are public. Timing, unusual amounts and a small number of users can link a deposit to a withdrawal. Nodes and relayers see IP addresses; use Tor to hide yours.\n"
}

// features describes what the vault does, for its realm page.
func features() string {
	return "## What it does\n\n" +
		"- **Private sends.** Pay any speakeasy1 address. The chain records that a valid transaction happened, not who paid whom or how much.\n" +
		"- **Any amount in, any amount out.** Deposit any amount, split and combine notes freely, and withdraw any amount to any address.\n" +
		"- **Relayers that cannot cheat.** A relayer can submit your withdrawal and pay its gas, so a fresh address needs no funds. Its fee, the amount and the recipient are fixed inside your proof, so it cannot change them.\n" +
		"- **Proofs from your own device.** Your wallet makes a Groth16 zero knowledge proof from your secret key, and this realm checks it in plain Gno with `crypto/bn254`. No operator, server or bridge sits in between.\n" +
		"- **Viewing keys for audits.** Share a read-only key with an auditor or accountant. They see your payments, the proofs guarantee that what they see matches the chain, and they can never spend.\n" +
		"- **Recovery from one key.** Every note is stored on chain, encrypted to its owner, so a wallet rebuilds its whole balance from the Secret Recovery Key alone.\n\n"
}

// links points to the app, the code and the paper, and to the status page
// when this deployment has one.
func links() string {
	s := "\n## Links\n\n" +
		"- [Web app](https://usespeakeasy.app)\n" +
		"- [Code on GitHub](https://github.com/speakeasy-gno/speakeasy)\n" +
		"- [Whitepaper (PDF)](https://github.com/speakeasy-gno/speakeasy/blob/main/docs/paper/speakeasy.pdf)\n"
	if StatusPage != "" {
		s += "- [Status page](" + strings.TrimPrefix(StatusPage, "gno.land") + ")\n"
	}
	return s
}
