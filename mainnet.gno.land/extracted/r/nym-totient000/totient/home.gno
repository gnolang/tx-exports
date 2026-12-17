// Package totient is Totient's front page on gnoweb. It stores nothing: every
// number on the page is read live from the Totient realms when it renders.
package totient

import (
	"strconv"
	"strings"

	"gno.land/r/nym-totient000/totient/account/v2"
	keys "gno.land/r/nym-totient000/totient/keys/v2"
	"gno.land/r/nym-totient000/totient/guestbook/v2"
	"gno.land/r/nym-totient000/totient/lab"
	"gno.land/r/nym-totient000/totient/poll/v2"
	login "gno.land/r/nym-totient000/totient/v2"
)

const (
	app  = "https://totient-phi.vercel.app"
	repo = "https://github.com/lazyKid64/Totient"
	ns   = "/r/nym-totient000/totient"
)

// Render shows what Totient is and its live numbers on this chain.
func Render(_ string) string {
	var b strings.Builder
	w := func(s ...string) {
		for _, x := range s {
			b.WriteString(x)
		}
	}

	w("# Totient\n\n",
		"**Sign in with Google. Use any Gno.land app. No wallet, no seed phrase.** ",
		"Totient checks Google's RS256 signature directly inside a Gno realm, with no separate proving service, ",
		"so any other realm can trust which Google account is acting with one call.\n\n",
		`<gno-button href="`, app, `/app" label="Sign in with Google" />`, "\n",
		`<gno-button href="`, app, `" label="Open the web app" variant="outline" />`, "\n",
		`<gno-button href="`, repo, `" label="Source code" variant="outline" />`, "\n\n",
		"**Try it in 2 minutes:** [sign in with Google](", app, "/app), [vote in the live poll](", app, "/poll), ",
		"then [try to break it in the Attack Lab](", app, "/lab) and [re-check your own sign-in](", app, "/check) in your browser.\n\n")

	w("<gno-columns>\n",
		"### Google sign-in, checked on chain\n",
		"Google's 2048-bit RSA signature is verified in GnoVM with `crypto/modexp`, for about 5.11M gas. **",
		itoa(stat(login.Render(""), "Logins")), "** sign-ins and **", itoa(stat(login.Render(""), "Identities")),
		"** Google identities so far.\n\n",
		`<gno-button href="`, ns, `/v2" label="Open the login realm" variant="outline" />`, "\n",
		"<gno-columns-sep />\n",
		"### One Google account, one vote\n",
		"Polls count one vote per Google account, and a linked wallet can vote too. **",
		itoa(votes()), "** votes across **", itoa(poll.Count()), "** polls.\n\n",
		`<gno-button href="`, app, `/poll" label="Vote in the live poll" variant="outline" />`, "\n",
		"<gno-columns-sep />\n",
		"### Gift links\n",
		"Turn GNOT into a link or QR code. Whoever opens it signs in with Google to claim it. **",
		itoa(account.AccountCount()), "** accounts, **", itoa(account.OpenClaims()), "** open gifts.\n\n",
		`<gno-button href="`, app, `/account" label="Open your account" variant="outline" />`, "\n",
		"</gno-columns>\n\n")

	w("<gno-columns>\n",
		"### Try to break it\n",
		"The Attack Lab runs **", itoa(lab.Count()-1), "** forged tokens, plus one real control, against the real verifier on chain: forged padding, `alg: none`, injected keys and more. None get in.\n\n",
		`<gno-button href="`, ns, `/lab" label="Open the Attack Lab" variant="outline" />`, "\n",
		"<gno-columns-sep />\n",
		"### Check it yourself\n",
		"Paste any sign-in transaction and your own browser re-verifies Google's signature. It trusts neither our server nor our relayer.\n\n",
		`<gno-button href="`, app, `/check" label="Check a login" variant="outline" />`, "\n",
		"<gno-columns-sep />\n",
		"### Add it to your realm\n",
		"Import Totient and call `Authorize`. The guestbook is a small working example, with **",
		itoa(guestbook.Count()), "** entries.\n\n",
		`<gno-button href="`, app, `/build" label="Get starter code" variant="outline" />`, "\n",
		"</gno-columns>\n\n")

	w("## Every feature\n\n",
		"**Sign-in and security**\n",
		"- **RS256 verified in Gno:** encode-then-compare RSA checking, so padding forgeries can't work. Passes all 259 Wycheproof RSA test vectors.\n",
		"- **Strict token parser:** one valid encoding per token, strict JSON, no duplicate fields, and dangerous header fields refused.\n",
		"- **Single-use, bound logins:** each Google login is tied to the chain, the realm, a browser session key and an expiry, and works once.\n",
		"- **No cross-app replay:** every action signature names the calling realm.\n",
		"- **20 rules checked on chain,** each with its own error and test.\n\n",
		"**Sessions and wallets**\n",
		"- **Locked browser sessions:** the session key lasts at most 1 hour and can't be copied out, even by scripts on the page.\n",
		"- **My Session page:** your live session and on-chain record, with one-click sign-out on chain.\n",
		"- **Optional wallet link:** link Adena or `gnokey` to your Google identity, with both a wallet signature and a fresh Google sign-in. Lasts 90 days.\n",
		"- **Storage refunds:** expired sessions are pruned, and anyone can call `Prune` to free storage.\n\n",
		"**GNOT with a Google account (beta)**\n",
		"- **Totient Account:** hold GNOT, pay another Google user or any `g1` address, and withdraw to a linked wallet. You sign the amount and recipient, so the relayer can't change them.\n",
		"- **Gift links:** send GNOT as a link or QR code. Claims are bound to the claimer, so nobody can front-run them, and the sender can take an unclaimed gift back.\n",
		"- **Account history:** every deposit, payment, withdrawal and gift, rebuilt from public chain events.\n\n",
		"**Apps and tools**\n",
		"- **[Live poll](", app, "/poll):** one vote per Google account, shareable by link or QR code.\n",
		"- **[Attack Lab](", app, "/lab):** crafted forgeries run against the real verifier on chain.\n",
		"- **[Check a login](", app, "/check):** your browser re-verifies any sign-in transaction with Google's published keys.\n",
		"- **[Public proof](", app, "/verify):** what the chain holds for any identity or linked wallet, as JSON.\n",
		"- **[Key watcher](", app, "/trust):** compares Google's keys with the on-chain registry every minute.\n",
		"- **[Realm Builder](", app, "/build):** templates for a poll, one claim per person, a wallet gate and a signed board.\n",
		"- **[Guestbook](", ns, "/guestbook/v2):** a small working realm built on Totient.\n\n")

	w("## How a Google sign-in reaches a realm\n\n",
		"1. **Your browser makes a session key** that can't be copied out, then sends you to Google, asking only for the basic `openid` login.\n",
		"2. **The login realm checks Google's token:** the RSA signature against Google's keys on chain, every claim, and a nonce bound to this chain, this realm and your session key. Each token works once.\n",
		"3. **Any realm calls `totient.Authorize`.** It checks your session key's signature, which names the calling realm, so it can't be replayed anywhere else.\n",
		"4. **A relayer pays the gas** but can't change what you signed. It can refuse to send, never forge.\n\n")

	w("## Add Google sign-in to your realm\n\n",
		"Your realm never handles tokens, nonces or RSA keys. It gets one stable identity per Google account.\n\n",
		"```go\n",
		"import totient \"gno.land/r/nym-totient000/totient/v2\"\n\n",
		"func Act(cur realm, payload, sessionPubHex string, seq int64, sigHex string) {\n",
		"\tidentity := totient.Authorize(cross(cur), sessionPubHex, \"myrealm:\"+payload, seq, sigHex)\n",
		"\t// identity is the same for this Google account in every realm.\n",
		"}\n",
		"```\n\n",
		"| Step | Gas |\n|---|---|\n",
		"| RS256 signature check | about 5.11M (0.17% of a block) |\n",
		"| Sign-in, once per session | about 24M |\n",
		"| Each action through `Authorize` | about 10M |\n\n")

	w("## What you are trusting\n\n",
		"Google's signature, the code of these realms (public, and fixed once deployed), and Google's public keys, which go on chain only with **",
		itoa(keys.Threshold()), " of ", itoa(len(keys.Attesters())),
		"** attester approvals after a 3-hour public delay, with veto and pause. Key registry paused: **", yesNo(keys.Paused()), "**.\n\n",
		"> [!NOTE] Pseudonymous, not anonymous\n",
		"> No email, name or photo goes on chain, but Google's account number (`sub`) is visible in each sign-in transaction.\n\n",
		"> [!WARNING] Hackathon software\n",
		"> Unaudited. Account and gift links are capped at 5 GNOT per identity and 25 GNOT in total.\n\n")

	w("## Everything, live on Gno.land mainnet\n\n",
		"| What | Where |\n|---|---|\n",
		"| RS256 verifier | [`/p/nym-totient000/rs256`](/p/nym-totient000/rs256) |\n",
		"| Strict token parser | [`/p/nym-totient000/jwt`](/p/nym-totient000/jwt) |\n",
		"| Login realm | [`", ns, "/v2`](", ns, "/v2) |\n",
		"| 2-of-3 key registry | [`", ns, "/keys/v2`](", ns, "/keys/v2) |\n",
		"| Account and gift links | [`", ns, "/account/v2`](", ns, "/account/v2) |\n",
		"| Poll | [`", ns, "/poll/v2`](", ns, "/poll/v2) |\n",
		"| Guestbook | [`", ns, "/guestbook/v2`](", ns, "/guestbook/v2) |\n",
		"| Attack Lab | [`", ns, "/lab`](", ns, "/lab) |\n",
		"| Web app | [totient-phi.vercel.app](", app, ") |\n",
		"| Source code | [github.com/lazyKid64/Totient](", repo, ") |\n")
	return b.String()
}

// stat reads one number from the login realm's stats table.
func stat(page, name string) int {
	key := "| " + name + " | "
	i := strings.Index(page, key)
	if i < 0 {
		return 0
	}
	rest := page[i+len(key):]
	if j := strings.Index(rest, " "); j >= 0 {
		rest = rest[:j]
	}
	n, err := strconv.Atoi(rest)
	if err != nil {
		return 0
	}
	return n
}

func votes() int {
	total := 0
	for id := 1; id <= poll.Count(); id++ {
		_, counts := poll.Results(id)
		for _, c := range counts {
			total += c
		}
	}
	return total
}

func itoa(n int) string { return strconv.Itoa(n) }

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}
