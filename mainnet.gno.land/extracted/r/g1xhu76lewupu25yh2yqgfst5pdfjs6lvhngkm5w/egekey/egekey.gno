package egekey

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const listLimit = 50

func Render(path string) string {
	if rest, ok := strings.CutPrefix(path, "device/"); ok {
		return renderDevice(rest)
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString(`# EgeKey

**Your Hardware. Your Keys. Your Trust.**

EgeKey is a hardware security device built around ESP32-S3 and an NXP SE050 secure element
(prototype: ESER board with SE050C1; product target: SE050E2). Its Gno.land key is generated
inside the secure element and never leaves it; every transaction is parsed, shown on the
device screen and approved with a physical button before the secure element signs it.

## Device registry
`)
	total, active, pending, revoked := Counts()
	b.WriteString("\n| Registered | Active | Pending | Revoked |\n|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(total) + " | " + strconv.Itoa(active) + " | " + strconv.Itoa(pending) +
		" | " + strconv.Itoa(revoked) + " |\n\n")

	if total == 0 {
		b.WriteString("No devices registered yet.\n")
	} else {
		b.WriteString("| # | Device | Label | Owner | Status |\n|---|---|---|---|---|\n")
		n := 0
		bySeq.ReverseIterate("", "", func(_ string, v any) bool {
			d := devices.Get(v.(string)).(*device)
			b.WriteString("| " + strconv.Itoa(d.seq) + " | [" + short(d.addr) + "](:device/" + d.addr.String() +
				") | " + sanitize.InlineText(d.label) + " | " + short(d.owner) + " | " + d.status + " |\n")
			n++
			return n >= listLimit
		})
		if total > listLimit {
			b.WriteString("\nShowing the latest " + strconv.Itoa(listLimit) + " registrations.\n")
		}
	}

	b.WriteString(`
## What a registration proves

- **Key ownership: yes.** The device registers itself with a native transaction signed by its
  own key (a direct MsgCall: the caller address is the key's address), and the realm checks
  that the public key it publishes hashes to that address.
- **Owner consent: yes.** A device only becomes active when the owner it named accepts it.
- **Hardware attestation: no.** Nothing on chain shows that the key is inside a secure element
  or an EgeKey. Secure element attestation is verified off chain with gnoverify, not by this realm.

Register (device), Accept (owner) and Revoke (device or owner) only accept direct user
transactions. Each device address registers once; states move one way:
pending, active, revoked.
`)
	return b.String()
}

func renderDevice(addr string) string {
	v := devices.Get(addr)
	if v == nil {
		return "# Unknown device\n\n[Back to the registry](:)\n"
	}
	d := v.(*device)
	var b strings.Builder
	b.WriteString("# EgeKey device #" + strconv.Itoa(d.seq) + "\n\n")
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Address | `" + d.addr.String() + "` |\n")
	b.WriteString("| Public key (secp256k1, compressed) | `" + d.pubKey + "` |\n")
	b.WriteString("| Label | " + sanitize.InlineText(d.label) + " |\n")
	b.WriteString("| Owner | `" + d.owner.String() + "` |\n")
	b.WriteString("| Status | " + d.status + " |\n")
	b.WriteString("| Registered at block | " + strconv.FormatInt(d.registered, 10) + " |\n")
	if d.activated > 0 {
		b.WriteString("| Activated at block | " + strconv.FormatInt(d.activated, 10) + " |\n")
	}
	if d.status == StatusRevoked {
		b.WriteString("| Revoked at block | " + strconv.FormatInt(d.revoked, 10) + " |\n")
		b.WriteString("| Revoked by | `" + d.revokedBy.String() + "` |\n")
	}
	b.WriteString("\nKey ownership proven by a native transaction signature. No hardware attestation.\n\n")
	b.WriteString("[Back to the registry](:)\n")
	return b.String()
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
