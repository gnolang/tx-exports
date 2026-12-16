// Package coalseal is a coin-less quantum-recovery registry for Gno: one click
// to seal, the seed as the court of appeal.
//
// An account is SEALED by binding two Merkle roots of 64 one-time Lamport keys
// (one SHA-256, one Keccak-256). A normal seal is one transaction from the
// wallet (SealWithKey) and reveals nothing about the seed. Only when someone
// else sealed first does the owner prove the seed (SealWithXpub, or Escalate
// from any wallet), and that proof overturns the hostile seal while it is not
// final. After that nothing changes it.
//
// Any realm uses a seal with one call, and cannot forget to check it, because
// Authorize panics unless the signature is valid:
//
//	import "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
//
//	coalseal.Authorize(cross(cur), owner, leaf, "withdraw:"+to+":"+amount, proof)
//	// still running: the owner's quantum-safe signature over that payload was valid, once
//
// The registry holds no coins.
package coalseal

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport2"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
)

const (
	realmPath = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
	commitAge = 5
	pageSize  = 25
)

var (
	reg    *sealcore.Registry // never exported, never returned
	params sealcore.Params
)

func init() {
	params = sealcore.ChainParams(runtime.ChainID())
	r, err := sealcore.New(sealcore.Config{
		Instance: realmPath, ChainID: runtime.ChainID(), N: commitAge, K: params.K, D2: params.D2,
	})
	if err != nil {
		panic(err.Error())
	}
	reg = r
}

func height() int64 { return runtime.ChainHeight() }

func isSession() bool {
	_, _, _, s := runtime.GetSessionInfo()
	return s
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// noCoins aborts a call that takes no coins when coins are attached: they would stay here for good.
// It applies only when the call comes straight from a user (rule C): a realm that calls in, such as a
// fee-charging front end, may forward coins and must still work.
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic("this call takes no coins: send none")
	}
}

func u31(n int64, what string) uint32 {
	if n < 0 || n >= 0x80000000 {
		panic(what + " must be in 0..2147483647")
	}
	return uint32(n)
}

func i(n int64) string { return strconv.FormatInt(n, 10) }

// ---------------------------------------------------------------- writes

// SealWithKey seals the CALLER's account to two Lamport roots (64 hex chars
// each: the SHA-256 and the Keccak-256 Merkle root of 64 one-time keys made
// from recovery words that are NOT the wallet's seed phrase). One transaction,
// nothing about the seed is revealed. Works only if the account has no seal.
// The seal is final after K blocks (about 24 h on mainnet); until then anyone
// who proves the seed (SealWithXpub or Escalate) overturns it. Master key only.
func SealWithKey(cur realm, rootSha, rootKec string) {
	noCoins(cur)
	b, err := reg.SealWithKey(sealcore.KeyInput{
		Caller: cur.Previous().Address(), IsSession: isSession(), RootShaHex: rootSha, RootKecHex: rootKec,
	}, height())
	check(err)
	emitSeal(cur.Previous().Address(), b)
}

// Commit records a 64-hex-char hash. Each tier has its own commit:
//
//	xpub:     sha256("coalseal:commit:v4:xpub:" || addr_ascii || rootSha32 || rootKec32 || salt32 || sha256(pub33 || chain32))
//	ancestor: sha256("coalseal:commit:v4:ancestor:" || addr_ascii || rootSha32 || rootKec32 || salt32 || k32 || c32)  (no account, no index: R9)
//
// (pub33 and chain32 are the ACCOUNT-level xpub m/44'/118'/a'). The ancestor commit
// binds the ancestor secret itself, so nobody can pre-commit for tier 2 without
// already knowing it. Anyone may commit. It returns the height at which h was
// first seen; a reveal is allowed 5 blocks later.
func Commit(cur realm, hHex string) int64 {
	noCoins(cur)
	c, created, err := reg.Commit(cur.Previous().Address(), hHex, height())
	check(err)
	if created {
		chain.Emit("Commit", "h", c.HHex, "height", i(c.Height))
	}
	return c.Height
}

// SealWithXpub (tier 1) binds addr with the ACCOUNT-level xpub proof: pub (33
// bytes hex), chain (32 bytes hex), the address index, the two roots and the
// salt used in the commit. Must be sent by addr itself, master key only. It
// replaces a key seal that is not final; it never replaces another xpub seal
// (the first one stands). A tier 2 seal is replaced only by an earlier ancestor commit (see Escalate). Final after D2 blocks.
func SealWithXpub(cur realm, addr address, pub, chainCode string, index int64, rootSha, rootKec, salt string) {
	noCoins(cur)
	b, err := reg.SealWithXpub(sealcore.XpubInput{
		Caller: cur.Previous().Address(), IsSession: isSession(), Addr: addr, PubHex: pub, ChainHex: chainCode,
		Index: u31(index, "index"), RootShaHex: rootSha, RootKecHex: rootKec, SaltHex: salt,
	}, height())
	check(err)
	emitSeal(addr, b)
}

// Escalate (tier 2) binds addr with the COIN-level hardened key m/44'/118' (k,
// c hex), BIP-32 account and index (the commit binds neither: R9). It beats any key or xpub seal that is not
// final, and nothing replaces it. It needs the ancestor commit. WARNING: it
// publishes the hardened coin-type-118 key: afterwards every other account of
// this seed, gno.land addresses included, and every Cosmos-family account
// (Cosmos Hub, Osmosis, ...), can be sealed by strangers and drained. Move the
// coins out of all of them FIRST. Any caller may send it: the proof is the deed.
func Escalate(cur realm, addr address, k, c string, account, index int64, rootSha, rootKec, salt string) {
	noCoins(cur)
	b, err := reg.Escalate(sealcore.EscalateInput{
		Caller: cur.Previous().Address(), Addr: addr, KHex: k, CHex: c, Account: u31(account, "account"),
		Index: u31(index, "index"), RootShaHex: rootSha, RootKecHex: rootKec, SaltHex: salt,
	}, height())
	check(err)
	emitSeal(addr, b)
}

// Rotate moves addr's FINAL seal to new roots. proof is a one-time signature
// (33,152 bytes, base64 as a transaction argument) by leaf 63, the leaf reserved
// for it, under the CURRENT roots over the payload "rotate:<newRootSha>:<newRootKec>"
// with this realm as consumer. The new roots must be roots this account has
// never used (either tree). They are final at once, the leaf map is cleared,
// the tier and the original heights stay. Anyone may relay it, session keys
// included: the signature is the authority.
func Rotate(cur realm, addr address, newRootSha, newRootKec string, leaf int64, proof []byte) {
	noCoins(cur)
	if leaf < 0 || leaf >= sealcore.Leaves {
		panic("leaf must be in 0..63")
	}
	b, err := reg.Rotate(sealcore.RotateInput{
		Caller: cur.Previous().Address(), Addr: addr, NewShaHex: newRootSha, NewKecHex: newRootKec,
		Leaf: int(leaf), Proof: proof,
	}, height())
	check(err)
	chain.Emit("Rotate", "addr", string(addr), "root_sha256", b.RootShaHex, "root_keccak256", b.RootKecHex, "epoch", strconv.Itoa(b.Epoch))
}

// Authorize is for OTHER REALMS (call it with cross(cur)). It PANICS unless
// addr has a FINAL seal and proof is a valid, unused one-time signature of that
// seal over
//
//	coalseal:authorize:v4:<chain_id>:<this realm path>:<calling realm path>:<addr>:<rootSha>:<rootKec>:<epoch>:<leaf>:<payload>
//
// It then burns the leaf. Leaf 63 is reserved for Rotate and refused here. There is no return value to forget to check: a
// consumer that ignores everything still cannot pay on an invalid signature,
// because the panic aborts the whole transaction. proof is 33,152 bytes. User
// calls are refused.
func Authorize(cur realm, addr address, leaf int64, payload string, proof []byte) {
	prev := cur.Previous()
	if prev.IsUserCall() || prev.PkgPath() == "" {
		panic("Authorize must be called by a realm, not by a user")
	}
	if leaf < 0 || leaf >= sealcore.Leaves {
		panic("leaf must be in 0..63")
	}
	check(reg.Authorize(addr, int(leaf), prev.PkgPath(), payload, proof, height()))
	chain.Emit("Authorize", "addr", string(addr), "leaf", i(leaf), "consumer", prev.PkgPath())
}

func emitSeal(addr address, b sealcore.BindingView) {
	chain.Emit("Seal", "addr", string(addr), "kind", b.Kind, "root_sha256", b.RootShaHex, "root_keccak256", b.RootKecHex,
		"final_height", i(b.FinalHeight))
}

// ---------------------------------------------------------------- reads (callable by any realm)

// IsSealed reports a FINAL seal.
func IsSealed(addr address) bool { return reg.IsSealed(addr, height()) }

// IsBound reports any seal, provisional or final.
func IsBound(addr address) bool { return reg.IsBound(addr) }

// SealInfo returns the seal kind ("key", "xpub" or "ancestor"), the height its
// current window started, the height it becomes final, and whether it is final
// now. ("", 0, 0, false) if the account has no seal.
func SealInfo(addr address) (kind string, bindHeight, finalHeight int64, final bool) {
	b := reg.Binding(addr, height())
	return b.Kind, b.BindHeight, b.FinalHeight, b.Final
}

// Roots returns the bound SHA-256 and Keccak-256 Merkle roots in hex ("", "" if none).
func Roots(addr address) (string, string) {
	b := reg.Binding(addr, height())
	return b.RootShaHex, b.RootKecHex
}

// Epoch counts the rotations of addr's seal; it is part of every signed message.
func Epoch(addr address) int64 { return int64(reg.Binding(addr, height()).Epoch) }

// RootUsed reports whether a root (64 hex characters, SHA-256 or Keccak-256) was EVER bound by a seal or
// a rotation, to any address. A root set belongs to one address, so a root that is used is never reused.
func RootUsed(root string) bool { return reg.RootUsed(root) }

// LeafMask is the bit mask of used one-time leaves (bit i set = leaf i used).
func LeafMask(addr address) uint64 { return reg.Binding(addr, height()).LeafMask }

// LeafUsed reports whether leaf 0..63 of addr's seal was burned.
func LeafUsed(addr address, leaf int64) bool { return reg.LeafUsed(addr, int(leaf)) }

// NextLeaf is the lowest unused leaf 0..62 of addr's seal, -1 if unsealed or all 63 are used (63 is reserved for Rotate).
func NextLeaf(addr address) int64 { return int64(reg.NextLeaf(addr)) }

// CommitInfo reads one commit: whether it exists, the block it was first recorded in, the first block
// a reveal may use it (height + N), and the current block. Public data only; the rescue tool calls it
// before it sends any secret anywhere, to see that the commit exists and is old enough.
func CommitInfo(hHex string) (found bool, recordedAt, readyAt, now int64) {
	now = height()
	c := reg.GetCommit(hHex)
	if !c.Found {
		return false, 0, 0, now
	}
	return true, c.Height, c.Height + commitAge, now
}

// Windows returns K (key seal window), D2 (xpub and ancestor window) and the
// commit age N, all in blocks, for this chain.
func Windows() (k, d2, n int64) { return params.K, params.D2, commitAge }

// ---------------------------------------------------------------- render

func network() string {
	id := runtime.ChainID()
	switch {
	case id == "onyx-1":
		return "TESTNET (" + id + ")"
	case sealcore.IsTestnet(id):
		return "LOCAL/TEST (" + id + ")"
	}
	return "MAINNET (" + id + ")"
}

func short(s string) string {
	if len(s) <= 16 {
		return s
	}
	return s[:8] + "…" + s[len(s)-6:]
}

func link(sub string) string {
	p := realmPath[strings.Index(realmPath, "/"):]
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

func page(path, name string) (int, bool) {
	if path == name {
		return 0, true
	}
	if !strings.HasPrefix(path, name+"/") {
		return 0, false
	}
	n, err := strconv.Atoi(strings.TrimPrefix(path, name+"/"))
	if err != nil || n < 1 || n > 1000000 {
		return 0, false
	}
	return n - 1, true
}

func pager(name string, pg, rows int) string {
	s := ""
	if pg > 0 {
		s += "[newer](" + link(name+"/"+strconv.Itoa(pg)) + ") "
	}
	if rows >= pageSize {
		s += "[older](" + link(name+"/"+strconv.Itoa(pg+2)) + ")"
	}
	return s + "\n"
}

func header(title string) string {
	return "# " + title + "\n\n**Quantum recovery registry** · network **" + network() + "** · block " + i(height()) + " (LIVE)\n\n"
}

func hours(blocks int64) string {
	// about 4 s per block on mainnet
	mins := blocks * 4 / 60
	if mins >= 120 {
		return strconv.FormatInt(mins/60, 10) + " hours"
	}
	return strconv.FormatInt(mins, 10) + " minutes"
}

// Render paths: "" (what it is and how to use it), import, account/<addr>,
// sealed[/page], events[/page], commit/<hex>, ai (JSON).
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "import":
		return renderImport()
	case path == "ai":
		return renderAI()
	case strings.HasPrefix(path, "account/"):
		a := address(strings.TrimPrefix(path, "account/"))
		if !a.IsValid() {
			return "# Not found\n\nThat is not a valid gno.land address.\n"
		}
		return renderAccount(a)
	case strings.HasPrefix(path, "commit/"):
		h := strings.TrimPrefix(path, "commit/")
		if !isHex64(h) {
			return "# Not found\n\nA commit hash is 64 hexadecimal characters.\n"
		}
		return renderCommit(h)
	}
	if p, ok := page(path, "sealed"); ok {
		return renderSealed(p)
	}
	if p, ok := page(path, "events"); ok {
		return renderEvents(p)
	}
	return "# Not found\n\nThis page does not exist. Try [the overview](" + link("") + ").\n"
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return true
}

func renderHome() string {
	t := reg.Totals()
	var b strings.Builder
	b.WriteString(header("Seal your account against a quantum break"))
	b.WriteString("**What this is.** Today your account is protected by one private key. If that key leaks, or a quantum computer can read it, whoever has it can empty the account. " +
		"Sealing registers a second, quantum-safe lock for your address: a set of 64 one-time signature keys that you make from 24 separate recovery words. " +
		"Apps that use this registry (for example a Coalmine vault) then release coins only for a signature from that lock.\n\n")
	b.WriteString("**What you do.** One transaction from your wallet: `SealWithKey`. You paste the two roots that the Coalmine rescue tool printed. Nothing about your wallet's seed phrase is sent. ")
	b.WriteString("Your seal becomes final after " + i(params.K) + " blocks (about " + hours(params.K) + " on mainnet).\n\n")
	b.WriteString("**What it costs.** The transaction gas fee, plus a small refundable-style storage deposit for the few hundred bytes it stores. No coins are held here.\n\n")
	b.WriteString("**What can go wrong.** Read this before you seal.\n\n")
	b.WriteString("- If a thief with your leaked key seals first, the seal looks theirs. You can overturn it, inside the window, by proving you own the seed (`SealWithXpub` from the account, or `Escalate` from any wallet). After the window it is final and you lose the fight, so seal early and watch your account.\n")
	b.WriteString("- Lose the 24 recovery words and you cannot sign. Keep them offline, apart from your wallet seed phrase.\n")
	b.WriteString("- You have 63 one-time keys. Each signs once. The 64th is kept back for `Rotate`, which moves you to brand-new roots (new recovery words, never used before) so you can always renew. Rotate before the 63 are gone.\n")
	b.WriteString("- `Escalate` is the last resort. " + sealcore.EscalateWarning + "\n\n")
	b.WriteString("## Status (LIVE)\n\n| | |\n|---|---|\n")
	b.WriteString("| Sealed accounts (provisional + final) | " + strconv.Itoa(t.Sealed) + " |\n")
	b.WriteString("| Commits / seal events / rotations | " + strconv.Itoa(t.Commits) + " / " + strconv.Itoa(t.Events) + " / " + strconv.Itoa(t.Rotations) + " |\n")
	b.WriteString("| One-time keys burned | " + strconv.Itoa(t.LeavesUsed) + " |\n")
	b.WriteString("| Windows | key seal " + i(params.K) + " blocks, xpub and ancestor seal " + i(params.D2) + " blocks, commit age " + strconv.Itoa(commitAge) + " blocks |\n\n")
	b.WriteString("## The rules in short\n\n")
	b.WriteString("1. A key seal works only on an account with no seal and never replaces anything.\n")
	b.WriteString("2. Only a stronger kind replaces a seal that is not final yet: key, then xpub, then ancestor. Inside the ancestor kind only a strictly earlier ancestor commit replaces; a tie or a later commit does not.\n")
	b.WriteString("3. Each replacement starts a fresh window, so the owner always has time to answer. The ancestor proof needs its own commit, which cannot be made without the ancestor secret.\n")
	b.WriteString("4. Rotation only accepts roots this account has never used, and roots no other account has ever used: one root set belongs to one address, ever.\n")
	b.WriteString("5. Once final, nothing replaces a seal, not even the seed. A seed that leaks later changes nothing.\n\n")
	b.WriteString("## Pages\n\n- [Use a seal from your realm](" + link("import") + ")\n- [Sealed accounts](" + link("sealed") + ")\n- [Seal events](" + link("events") + ")\n")
	b.WriteString("- Account: `" + link("account/<your g1 address>") + "` · Commit: `" + link("commit/<hex>") + "`\n- Machine-readable: [ai](" + link("ai") + ")\n- All functions with forms: [$help](" + link("") + "$help)\n\n")
	b.WriteString("## Seal now\n\n<gno-form exec=\"SealWithKey\">\n<gno-input name=\"rootSha\" placeholder=\"SHA-256 root, 64 hex chars\" />\n<gno-input name=\"rootKec\" placeholder=\"Keccak-256 root, 64 hex chars\" />\n</gno-form>\n")
	return b.String()
}

func renderImport() string {
	var b strings.Builder
	b.WriteString(header("Use a seal from your realm"))
	b.WriteString("```go\nimport \"" + realmPath + "\"\n\n")
	b.WriteString("// who may act: only a final seal\nif !coalseal.IsSealed(owner) { panic(\"owner is not sealed\") }\n\n")
	b.WriteString("// payload describes the action, e.g. \"withdraw:<to>:<amount>\"; the owner signed it with one-time leaf <leaf>\n")
	b.WriteString("coalseal.Authorize(cross(cur), owner, leaf, payload, proof)\n// the signature was valid and the leaf is burned: act on payload now\n```\n\n")
	b.WriteString("`Authorize` has no return value and panics on any problem, so it cannot be ignored. `proof` is 33,152 bytes (pass it as `[]byte`; transaction arguments are base64).\n\n")
	b.WriteString("Signed message: `coalseal:authorize:v4:<chain_id>:" + realmPath + ":<your realm path>:<addr>:<rootSha>:<rootKec>:<epoch>:<leaf>:<payload>`. ")
	b.WriteString("Each tree signs the digest of that text with its own hash. A signature works once, for your realm and your payload only, and is useless after a rotation.\n\n")
	b.WriteString("Reads: `IsSealed(addr) bool`, `IsBound(addr) bool`, `SealInfo(addr) (kind, bindHeight, finalHeight, final)`, `Roots(addr) (sha, kec)`, `Epoch(addr)`, `LeafMask(addr)`, `NextLeaf(addr)`, `Windows() (k, d2, n)`.\n\n")
	b.WriteString("Example consumer: `gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coaltips`.\n")
	return b.String()
}

func renderAccount(addr address) string {
	bv := reg.Binding(addr, height())
	var b strings.Builder
	b.WriteString(header("Account " + string(addr)))
	if !bv.Bound {
		b.WriteString("Not sealed. [How to seal](" + link("") + ").\n")
		return b.String()
	}
	state := "provisional until block " + i(bv.FinalHeight) + " (a stronger proof can still replace it)"
	if bv.Final {
		state = "FINAL since block " + i(bv.FinalHeight) + " (nothing can replace it)"
	}
	b.WriteString("| | (LIVE) |\n|---|---|\n| Seal | " + bv.Kind + " proof, " + state + " |\n")
	b.WriteString("| SHA-256 root | `" + bv.RootShaHex + "` |\n| Keccak-256 root | `" + bv.RootKecHex + "` |\n")
	b.WriteString("| Window started / commit height | " + i(bv.BindHeight) + " / " + i(bv.CommitHeight) + " |\n")
	b.WriteString("| Sent by | " + string(bv.Claimer) + " |\n| Replacements / rotations | " + strconv.Itoa(bv.Overrides) + " / " + strconv.Itoa(bv.Epoch) + " |\n")
	b.WriteString("| Keys used | " + strconv.Itoa(bv.LeavesUsed) + " of 64 (mask " + strconv.FormatUint(bv.LeafMask, 10) + ") |\n")
	return b.String()
}

func renderCommit(hHex string) string {
	c := reg.GetCommit(hHex)
	var b strings.Builder
	b.WriteString(header("Commit"))
	if !c.Found {
		b.WriteString("No commit with this hash.\n")
		return b.String()
	}
	b.WriteString("- hash: `" + c.HHex + "`\n- first seen at block " + i(c.Height) + " (RECORDED) from " + string(c.Committer) +
		"\n- reveal allowed from block " + i(c.Height+commitAge) + "\n")
	return b.String()
}

func renderSealed(pg int) string {
	var b strings.Builder
	b.WriteString(header("Sealed accounts, page " + strconv.Itoa(pg+1)))
	as := reg.Sealed(pg*pageSize, pageSize)
	if len(as) == 0 {
		b.WriteString("None.\n")
		return b.String()
	}
	b.WriteString("| account | seal | status |\n|---|---|---|\n")
	for _, a := range as {
		bv := reg.Binding(a, height())
		st := "provisional"
		if bv.Final {
			st = "final"
		}
		b.WriteString("| [" + short(string(a)) + "](" + link("account/"+string(a)) + ") | " + bv.Kind + " | " + st + " |\n")
	}
	b.WriteString("\n" + pager("sealed", pg, len(as)))
	return b.String()
}

func renderEvents(pg int) string {
	var b strings.Builder
	b.WriteString(header("Seal events, page " + strconv.Itoa(pg+1)))
	b.WriteString("Each row binds an account to Lamport roots, or rotates them. A key seal is provisional for " + i(params.K) +
		" blocks and an xpub or ancestor seal for " + i(params.D2) + ": a stronger proof, or an earlier commit of the same kind, replaces it. " +
		sealcore.EscalateWarning + "\n\n")
	es := reg.Events(pg*pageSize, pageSize)
	if len(es) == 0 {
		b.WriteString("None yet.\n")
		return b.String()
	}
	b.WriteString("| # | block | account | kind | SHA-256 root | commit | replaced |\n|---|---|---|---|---|---|---|\n")
	for _, e := range es {
		rep := "-"
		if e.ReplacedRoot != "" {
			rep = e.ReplacedKind + " " + short(e.ReplacedRoot)
		}
		b.WriteString("| " + strconv.FormatUint(e.Seq, 10) + " | " + i(e.Height) + " | [" + short(string(e.Addr)) + "](" + link("account/"+string(e.Addr)) + ") | " +
			e.Kind + " | `" + short(e.RootShaHex) + "` | " + i(e.CommitHeight) + " | " + rep + " |\n")
	}
	b.WriteString("\n" + pager("events", pg, len(es)))
	return b.String()
}

func renderAI() string {
	t := reg.Totals()
	return "{\"realm\":\"" + realmPath + "\",\"network\":\"" + network() + "\",\"chain_id\":\"" + runtime.ChainID() + "\",\"height\":" + i(height()) +
		",\"params\":{\"K\":" + i(params.K) + ",\"D2\":" + i(params.D2) + ",\"W\":" + i(params.W) + ",\"N\":" + strconv.Itoa(commitAge) +
		",\"leaves\":" + strconv.Itoa(sealcore.Leaves) + ",\"proof_bytes\":" + strconv.Itoa(lamport2.ProofLen) + "}" +
		",\"totals\":{\"sealed\":" + strconv.Itoa(t.Sealed) + ",\"commits\":" + strconv.Itoa(t.Commits) + ",\"events\":" + strconv.Itoa(t.Events) +
		",\"rotations\":" + strconv.Itoa(t.Rotations) + ",\"leaves_used\":" + strconv.Itoa(t.LeavesUsed) + "}" +
		",\"formats\":{\"commit_xpub\":\"sha256('coalseal:commit:v4:xpub:' || addr_ascii || rootSha32 || rootKec32 || salt32 || sha256(pub33 || chain32))\",\"commit_ancestor\":\"sha256('coalseal:commit:v4:ancestor:' || addr_ascii || rootSha32 || rootKec32 || salt32 || k32 || c32)\"" +
		",\"authorize\":\"coalseal:authorize:v4:<chain_id>:" + realmPath + ":<consumer realm path>:<addr>:<rootSha hex>:<rootKec hex>:<epoch>:<leaf>:<payload>\"" +
		",\"rotate_payload\":\"rotate:<newRootSha hex>:<newRootKec hex>, consumer = " + realmPath + "\"}" +
		",\"escalate_warning\":\"" + sealcore.EscalateWarning + "\"}"
}
