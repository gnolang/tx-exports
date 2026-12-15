// Package coalqrc is a coin-less Quantum Recovery Commit registry for Gno.
//
// An account is SEALED by binding two Merkle roots of 64 one-time Lamport keys
// (one SHA-256, one Keccak-256: the format of the Gno laws). The seal is
// anchored to the SEED: it needs a BIP-32 xpub proof (Seal) or a hardened
// ancestor proof (Escalate), never just the possibly leaked private key of the
// address. So a thief who holds only the key cannot register first.
//
// Any realm can use a seal with one import:
//
//	import "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
//
//	if !coalqrc.IsSealed(owner) { panic("owner is not sealed") }
//	if err := coalqrc.Authorize(cross(cur), owner, leaf, payload, sig, other, pathSha, pathKec); err != nil {
//		panic(err.Error())
//	}
//	// payload was signed by owner's quantum-safe key, once: act on it
//
// The registry holds no coins.
package coalqrc

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/qrc"
)

const (
	realmPath  = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalqrc"
	commitAge  = 5
	maxPayload = 1024
	pageSize   = 25
)

var (
	reg    *qrc.Registry // never exported, never returned
	params qrc.Params
)

func init() {
	params = qrc.ChainParams(runtime.ChainID())
	r, err := qrc.New(qrc.Config{Instance: realmPath, N: commitAge, D2: params.D2})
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

func u31(n int64, what string) uint32 {
	if n < 0 || n >= 0x80000000 {
		panic(what + " must be in 0..2147483647")
	}
	return uint32(n)
}

func i(n int64) string { return strconv.FormatInt(n, 10) }

// ---------------------------------------------------------------- writes

// Commit records h = sha256(addr_ascii || rootSha32 || rootKec32 || salt32 ||
// sha256(pub33 || chain32)) (64 hex chars; pub33/chain32 = the ACCOUNT-level
// xpub m/44'/118'/a'). Anyone may commit. Returns the height at which h was first seen.
func Commit(cur realm, hHex string) int64 {
	c, created, err := reg.Commit(cur.Previous().Address(), hHex, height())
	check(err)
	if created {
		chain.Emit("Commit", "h", c.HHex, "height", i(c.Height))
	}
	return c.Height
}

// Seal binds addr to the dual Lamport roots with the ACCOUNT-level xpub proof:
// pubHex (33 B), chainHex (32 B), address index, then rootShaHex, rootKecHex
// (the SHA-256 and Keccak-256 Merkle roots of 64 Lamport keys) and saltHex.
// Needs a commit at least 5 blocks old and must be sent by addr itself (the
// key signs the tx, the seed supplies the xpub). Provisional for D2 blocks.
func Seal(cur realm, addr address, pubHex, chainHex string, index int64, rootShaHex, rootKecHex, saltHex string) {
	b, err := reg.Seal(qrc.SealInput{
		Caller: cur.Previous().Address(), IsSession: isSession(), Addr: addr, PubHex: pubHex, ChainHex: chainHex,
		Index: u31(index, "index"), RootShaHex: rootShaHex, RootKecHex: rootKecHex, SaltHex: saltHex,
	}, height())
	check(err)
	chain.Emit("Seal", "addr", string(addr), "kind", b.Kind, "root_sha256", b.RootShaHex, "root_keccak256", b.RootKecHex, "final_height", i(b.FinalHeight))
}

// Escalate binds addr with the COIN-level hardened key m/44'/118' (kHex,
// cHex), BIP-32 account and index. It beats any xpub seal while that seal is
// provisional. WARNING: it reveals the hardened coin-type-118 key, which
// exposes EVERY Cosmos-family account of this seed (Cosmos Hub, Osmosis, ...):
// migrate those accounts afterwards. Any caller may send it: the proof is the deed.
func Escalate(cur realm, addr address, kHex, cHex string, account, index int64, rootShaHex, rootKecHex, saltHex string) {
	b, err := reg.Escalate(qrc.EscalateInput{
		Caller: cur.Previous().Address(), Addr: addr, KHex: kHex, CHex: cHex, Account: u31(account, "account"),
		Index: u31(index, "index"), RootShaHex: rootShaHex, RootKecHex: rootKecHex, SaltHex: saltHex,
	}, height())
	check(err)
	chain.Emit("Seal", "addr", string(addr), "kind", b.Kind, "root_sha256", b.RootShaHex, "root_keccak256", b.RootKecHex, "final_height", i(b.FinalHeight))
}

// Authorize is for OTHER REALMS (call it with cross(cur)). It verifies one
// Lamport one-time signature of addr's final seal over
//
//	coalqrc:authorize:v1:<chain_id>:<this realm path>:<calling realm path>:<addr>:<leaf>:<payload>
//
// and burns the leaf, so a signature is valid once, for one consumer realm and
// one payload. It returns nil on success. On any error nothing changes (the
// leaf is not burned). Direct user calls are refused.
func Authorize(cur realm, addr address, leaf int64, payload, sigHex, otherHex, pathShaHex, pathKecHex string) error {
	prev := cur.Previous()
	if prev.IsUserCall() || prev.PkgPath() == "" {
		return errors.New("Authorize must be called by a realm, not by a user")
	}
	if leaf < 0 || leaf >= qrc.Leaves {
		return errors.New("leaf must be in 0..63")
	}
	if len(payload) > maxPayload {
		return errors.New("payload too long (max " + strconv.Itoa(maxPayload) + " bytes)")
	}
	msg := qrc.AuthMessage(runtime.ChainID(), realmPath, prev.PkgPath(), addr, int(leaf), payload)
	err := reg.Authorize(addr, int(leaf), []byte(msg), qrc.Proof{
		SigHex: sigHex, OtherHex: otherHex, PathShaHex: pathShaHex, PathKecHex: pathKecHex,
	}, height())
	if err != nil {
		return err
	}
	chain.Emit("Authorize", "addr", string(addr), "leaf", i(leaf), "consumer", prev.PkgPath())
	return nil
}

// ---------------------------------------------------------------- reads (callable by any realm)

// IsSealed reports a FINAL seal. This is also the on-chain signal a governance
// process could consult before freezing an account that has no Quantum
// Recovery Commit.
func IsSealed(addr address) bool { return reg.IsSealed(addr, height()) }

// IsBound reports any seal, provisional or final.
func IsBound(addr address) bool { return reg.IsBound(addr) }

// Roots returns the bound SHA-256 and Keccak-256 Merkle roots in hex ("", "" if none).
func Roots(addr address) (string, string) {
	b := reg.Binding(addr, height())
	return b.RootShaHex, b.RootKecHex
}

// SealInfo returns the proof kind ("xpub" or "ancestor"), the bind height and
// whether the seal is final. ("", 0, false) if the account has no seal.
func SealInfo(addr address) (string, int64, bool) {
	b := reg.Binding(addr, height())
	return b.Kind, b.BindHeight, b.Final
}

// LeafUsed reports whether leaf 0..63 of addr was burned.
func LeafUsed(addr address, leaf int64) bool { return reg.LeafUsed(addr, int(leaf)) }

// LeavesUsed counts the burned leaves of addr's seal (0..64).
func LeavesUsed(addr address) int64 { return int64(reg.Binding(addr, height()).LeavesUsed) }

// DisputeWindow is D2 in blocks for this chain (20 testnet, 1200 mainnet).
func DisputeWindow() int64 { return params.D2 }

// ---------------------------------------------------------------- render

func network() string {
	id := runtime.ChainID()
	switch {
	case id == "onyx-1":
		return "TESTNET (" + id + ")"
	case qrc.IsTestnet(id):
		return "LOCAL/TEST (" + id + ")"
	}
	return "MAINNET-PARAMS (" + id + ")"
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
	return "# " + title + "\n\n**Quantum Recovery Commit registry** · network **" + network() + "** · block " + i(height()) + " (LIVE)\n\n"
}

// Render paths: "" (overview + how-to), account/<addr>, sealed[/page],
// rescues[/page], commit/<hex>, import, ai (JSON).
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
		return renderAccount(address(strings.TrimPrefix(path, "account/")))
	case strings.HasPrefix(path, "commit/"):
		return renderCommit(strings.TrimPrefix(path, "commit/"))
	}
	if p, ok := page(path, "sealed"); ok {
		return renderSealed(p)
	}
	if p, ok := page(path, "rescues"); ok {
		return renderRescues(p)
	}
	return "# Not found\n\nUnknown path `" + path + "`. Try [the overview](" + link("") + ").\n"
}

func renderHome() string {
	t := reg.Totals()
	var b strings.Builder
	b.WriteString(header("coalqrc: seal your account, anchored to your seed"))
	b.WriteString("Register two Merkle roots of 64 one-time Lamport keys (SHA-256 and Keccak-256) for your address. Any realm can then ask for a quantum-safe " +
		"signature with one call. The seal is anchored to the SEED (a BIP-32 xpub proof), not to the key: **a thief who only has your leaked private key cannot seal your account first.**\n\n")
	b.WriteString("## Status (LIVE)\n\n| | |\n|---|---|\n")
	b.WriteString("| Sealed accounts (provisional + final) | " + strconv.Itoa(t.Sealed) + " |\n")
	b.WriteString("| Commits / seal events | " + strconv.Itoa(t.Commits) + " / " + strconv.Itoa(t.Rescues) + " |\n")
	b.WriteString("| Lamport leaves burned by Authorize | " + strconv.Itoa(t.LeavesUsed) + " |\n")
	b.WriteString("| Dispute window D2 | " + i(params.D2) + " blocks |\n| Commit age N | " + strconv.Itoa(commitAge) + " blocks |\n\n")
	b.WriteString("## How to seal (3 steps)\n\n")
	b.WriteString("1. Build 64 Lamport keys offline (`tools/rescue`), keep the secret keys. Compute `h = sha256(addr_ascii || rootSha32 || rootKec32 || salt32 || sha256(pub33 || chain32))`, with `pub33 || chain32` the ACCOUNT-level xpub m/44'/118'/a'. Call `Commit(h)`.\n")
	b.WriteString("2. Wait " + strconv.Itoa(commitAge) + " blocks, then send `Seal(addr, pubHex, chainHex, index, rootShaHex, rootKecHex, saltHex)` **from the account itself**.\n")
	b.WriteString("3. After " + i(params.D2) + " more blocks the seal is final. Until then an earlier commit, or an Escalate proof, can still override it.\n\n")
	b.WriteString("Rules: the earliest valid commit wins; an xpub seal can be overridden inside D2 by an ancestor proof (Escalate); after D2 nothing can change it. Key-only callers can never seal.\n\n")
	b.WriteString("> **Warning: Escalate reveals the hardened coin-type-118 key m/44'/118' of your seed.** " + qrc.EscalateWarning + " It is the last-resort answer to a hostile seal.\n\n")
	b.WriteString("## Pages\n\n- [Use it from your realm: import snippet](" + link("import") + ")\n- [Sealed accounts](" + link("sealed") + ")\n- [Seal events / rescues](" + link("rescues") + ")\n")
	b.WriteString("- Account: `" + link("account/<your g1 address>") + "` · Commit: `" + link("commit/<hex>") + "`\n- Machine-readable: [ai](" + link("ai") + ")\n- Forms: [$help](" + link("") + "$help)\n\n")
	b.WriteString("## Commit (step 1)\n\n<gno-form exec=\"Commit\">\n<gno-input name=\"hHex\" placeholder=\"64 hex chars\" />\n</gno-form>\n")
	return b.String()
}

func renderImport() string {
	var b strings.Builder
	b.WriteString(header("Use a seal from your realm"))
	b.WriteString("```go\nimport \"" + realmPath + "\"\n\n")
	b.WriteString("// who may act: only a final, seed-anchored seal\nif !coalqrc.IsSealed(owner) { panic(\"owner is not sealed\") }\n\n")
	b.WriteString("// payload describes the action, e.g. \"withdraw:<to>:<amount>\"; the owner signed it with leaf <leaf>\n")
	b.WriteString("if err := coalqrc.Authorize(cross(cur), owner, leaf, payload, sigHex, otherHex, pathShaHex, pathKecHex); err != nil {\n\tpanic(err.Error())\n}\n// the one-time signature is verified and the leaf is burned: act on payload now\n```\n\n")
	b.WriteString("Signed message: `coalqrc:authorize:v1:<chain_id>:" + realmPath + ":<your realm path>:<addr>:<leaf>:<payload>`; the digest `keccak256(sha256(msg))` is signed by Lamport leaf `<leaf>`. ")
	b.WriteString("A signature is valid once, for your realm and your payload only.\n\nReads: `IsSealed(addr) bool`, `IsBound(addr) bool`, `Roots(addr) (sha, kec string)`, `SealInfo(addr) (kind string, height int64, final bool)`, `LeafUsed(addr, leaf) bool`.\n\n")
	b.WriteString("Example consumer: `gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coaltipjar`.\n")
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
	state := "provisional until block " + i(bv.FinalHeight) + " (an earlier commit or an ancestor proof can still replace it)"
	if bv.Final {
		state = "FINAL since block " + i(bv.FinalHeight)
	}
	b.WriteString("| | (LIVE) |\n|---|---|\n| Seal | " + bv.Kind + " proof, " + state + " |\n")
	b.WriteString("| SHA-256 root | `" + bv.RootShaHex + "` |\n| Keccak-256 root | `" + bv.RootKecHex + "` |\n")
	b.WriteString("| Commit height / bind height | " + i(bv.CommitHeight) + " / " + i(bv.BindHeight) + " |\n")
	b.WriteString("| Sent by | " + string(bv.Claimer) + " |\n| Overrides | " + strconv.Itoa(bv.Overrides) + " |\n")
	b.WriteString("| Leaves used | " + strconv.Itoa(bv.LeavesUsed) + " of 64 |\n")
	return b.String()
}

func renderCommit(hHex string) string {
	c := reg.GetCommit(hHex)
	var b strings.Builder
	b.WriteString(header("Commit"))
	if !c.Found {
		b.WriteString("No commit `" + hHex + "`.\n")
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
	b.WriteString("| account | proof | status |\n|---|---|---|\n")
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

func renderRescues(pg int) string {
	var b strings.Builder
	b.WriteString(header("Seal events, page " + strconv.Itoa(pg+1)))
	b.WriteString("Each row binds an account to Lamport roots. A seal is provisional for " + i(params.D2) +
		" blocks: an earlier commit, or an ancestor proof over an xpub proof, replaces it. " + qrc.EscalateWarning + "\n\n")
	rs := reg.Rescues(pg*pageSize, pageSize)
	if len(rs) == 0 {
		b.WriteString("None yet.\n")
		return b.String()
	}
	b.WriteString("| # | block | account | proof | SHA-256 root | commit | replaced |\n|---|---|---|---|---|---|---|\n")
	for _, r := range rs {
		rep := "-"
		if r.ReplacedRoot != "" {
			rep = r.ReplacedKind + " " + short(r.ReplacedRoot)
		}
		b.WriteString("| " + strconv.FormatUint(r.Seq, 10) + " | " + i(r.Height) + " | [" + short(string(r.Addr)) + "](" + link("account/"+string(r.Addr)) + ") | " +
			r.Kind + " | `" + short(r.RootShaHex) + "` | " + i(r.CommitHeight) + " | " + rep + " |\n")
	}
	b.WriteString("\n" + pager("rescues", pg, len(rs)))
	return b.String()
}

func renderAI() string {
	t := reg.Totals()
	return "{\"realm\":\"" + realmPath + "\",\"network\":\"" + network() + "\",\"chain_id\":\"" + runtime.ChainID() + "\",\"height\":" + i(height()) +
		",\"params\":{\"D2\":" + i(params.D2) + ",\"N\":" + strconv.Itoa(commitAge) + ",\"leaves\":" + strconv.Itoa(qrc.Leaves) + "}" +
		",\"totals\":{\"sealed\":" + strconv.Itoa(t.Sealed) + ",\"commits\":" + strconv.Itoa(t.Commits) + ",\"seal_events\":" + strconv.Itoa(t.Rescues) +
		",\"leaves_used\":" + strconv.Itoa(t.LeavesUsed) + "}" +
		",\"formats\":{\"commit\":\"sha256(addr_ascii || rootSha32 || rootKec32 || salt32 || sha256(pub33 || chain32))\"" +
		",\"authorize\":\"coalqrc:authorize:v1:<chain_id>:" + realmPath + ":<consumer realm path>:<addr>:<leaf>:<payload>; Lamport digest = keccak256(sha256(msg))\"}" +
		",\"escalate_warning\":\"reveals the hardened coin-type-118 key m/44'/118'; exposes every Cosmos-family account of the seed\"}"
}
