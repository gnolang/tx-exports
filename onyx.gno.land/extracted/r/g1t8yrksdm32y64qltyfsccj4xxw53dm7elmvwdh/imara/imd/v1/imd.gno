// Package imd holds IMD, the Imara Dollar, apart from any one collateral
// branch, so new collateral (ATOM, then USDC) can plug in later and mint the
// same IMD (Kene, 28 Dec 2026).
//
// Only registered branch realms may mint, burn or move IMD for their rules.
// A branch can burn or move only the IMD of the person signing the
// transaction or of its own accounts (reserve, pool, savings), never anyone
// else's, and its outstanding mint can never pass its ceiling. The GNOT branch
// is registered at deploy with a ceiling equal to its borrowing cap. The team
// council (2 of 3 keys) can register another branch or raise a ceiling after a
// 48-hour wait, and stop a branch minting or lower a ceiling at once. A branch
// whose minting is stopped can still burn and move, so its borrowers can repay.
package imd

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/council/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	Decimals = 6
	// The GNOT branch (protocol realm imara/v3), registered at deploy.
	GNOTBranch = "gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/v3"

	BlocksPerHour        int64 = 942
	ChangeDelayBlocks    int64 = 48 * BlocksPerHour
	ProposalExpiryBlocks int64 = 14 * 24 * BlocksPerHour
	CouncilThreshold           = 2
	GNOTBranchCeiling   uint64 = 20_000_000_000 // $20,000, the GNOT branch's launch cap
	ExecutionWindowBlocks int64 = 72 * BlocksPerHour
	maxAmount            uint64 = 1<<63 - 1

	CouncilSigner1 = "g1hept5w9kpy9ja48fen5h8q5xl7jg7k2jch9fhf"
	CouncilSigner2 = "g1uqfthka7l7as388wtnm3hmhg92d96mgecdfgzy"
	CouncilSigner3 = "g1jucmhsnchw3c33k8t53w3mdemf372nn783wfm6"

	KeyAddBranch    = "add_branch"
	KeyStopMinting  = "stop_minting"
	KeyAllowMinting = "allow_minting"
	KeyCeiling      = "ceiling"
	KeyAddSigner    = "add_signer"
	KeyRemoveSigner = "remove_signer"
	KeyThreshold    = "threshold"
)

const (
	ErrNotBranch       = "ERR_NOT_BRANCH"
	ErrMintingStopped  = "ERR_MINTING_STOPPED"
	ErrInsufficientIMD = "ERR_INSUFFICIENT_IMD"
	ErrAmountZero      = "ERR_AMOUNT_ZERO"
	ErrMath            = "ERR_MATH"
	ErrBadSetting      = "ERR_BAD_SETTING"
	ErrNotOwnIMD       = "ERR_NOT_OWN_IMD"
	ErrCeiling         = "ERR_CEILING"
	ErrBadSend         = "ERR_BAD_SEND"
	ErrNotSigner       = council.ErrNotSigner
	ErrNoProposal      = council.ErrNoProposal
)

var (
	token       *grc20.Token
	ledger      *grc20.PrivateLedger
	registryKey string
	branches    avl.Tree // realm path -> bool (may mint)
	ceilings    avl.Tree // realm path -> uint64
	outstanding avl.Tree // realm path -> uint64 minted minus burned by that branch
	board       *council.Council
)

func init(cur realm) {
	token, ledger = grc20.NewToken("Imara Dollar", "IMD", Decimals, 0, cur)
	registryKey = grc20reg.Register(cross(cur), token, "")
	branches.Set(GNOTBranch, true)
	ceilings.Set(GNOTBranch, GNOTBranchCeiling)
	board = council.New([]address{signerAddress(CouncilSigner1), signerAddress(CouncilSigner2), signerAddress(CouncilSigner3)},
		CouncilThreshold, ProposalExpiryBlocks)
	chain.Emit("imd_init", "registry_key", registryKey, "branch", GNOTBranch)
}

func signerAddress(s string) address {
	if len(s) > 6 && s[:6] == "UNSET_" {
		return chain.PackageAddress("gno.land/r/imara/unset/" + s)
	}
	return address(s)
}

// --- reads ---------------------------------------------------------------

func RegistryKey() string                     { return registryKey }
func TokenID() string                         { return token.ID() }
func TotalSupply() uint64                     { return uint64(token.TotalSupply()) }
func BalanceOf(who address) uint64            { return uint64(token.BalanceOf(who)) }
func Allowance(owner, spender address) uint64 { return uint64(token.Allowance(owner, spender)) }

// IsBranch reports whether path is a registered branch and whether it may mint.
func IsBranch(path string) (registered bool, mayMint bool) {
	v := branches.Get(path)
	if v == nil {
		return false, false
	}
	return true, v.(bool)
}

// --- branch calls ----------------------------------------------------------

// callingBranch returns the immediate caller's realm path if it is a
// registered branch. A user call or MsgRun is never a branch.
func callingBranch(cur realm) (string, bool) {
	prev := cur.Previous()
	if prev.IsUser() || prev.IsUserCall() {
		panic(ErrNotBranch)
	}
	path := prev.PkgPath()
	ok, mayMint := IsBranch(path)
	if !ok {
		panic(ErrNotBranch)
	}
	return path, mayMint
}

func getU(t *avl.Tree, k string) uint64 {
	v := t.Get(k)
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func Ceiling(path string) uint64     { return getU(&ceilings, path) }
func Outstanding(path string) uint64 { return getU(&outstanding, path) }

// ownedBy reports whether a branch may take IMD from this account: the
// person signing the transaction, the branch itself, or one of its accounts.
func ownedBy(path string, from address) bool {
	if from == unsafe.OriginCaller() {
		return true
	}
	branchAddr := chain.PackageAddress(path)
	if from == branchAddr {
		return true
	}
	for _, s := range []string{"/reserve", "/sp", "/savings"} {
		if from == chain.PackageAddress(string(branchAddr)+s) {
			return true
		}
	}
	return false
}

func noSend(cur realm) {
	if len(unsafe.OriginSend()) != 0 {
		panic(ErrBadSend)
	}
}

func Mint(cur realm, to address, amount uint64) {
	path, mayMint := callingBranch(cur)
	if !mayMint {
		panic(ErrMintingStopped)
	}
	if amount == 0 {
		return
	}
	out := Outstanding(path)
	if amount > maxAmount || amount > Ceiling(path) || out > Ceiling(path)-amount {
		panic(ErrCeiling)
	}
	if ledger.Mint(to, int64(amount)) != nil {
		panic(ErrMath)
	}
	outstanding.Set(path, out+amount)
	chain.Emit("imd_mint", "branch", path, "to", string(to), "amount", u(amount))
}

func Burn(cur realm, from address, amount uint64) {
	path, _ := callingBranch(cur)
	if amount == 0 {
		return
	}
	if !ownedBy(path, from) {
		panic(ErrNotOwnIMD)
	}
	if amount > maxAmount || ledger.Burn(from, int64(amount)) != nil {
		panic(ErrInsufficientIMD)
	}
	out := Outstanding(path)
	if amount >= out {
		out = 0
	} else {
		out -= amount
	}
	outstanding.Set(path, out)
	chain.Emit("imd_burn", "branch", path, "from", string(from), "amount", u(amount))
}

// Move lets a branch move IMD between accounts as its own rules require
// (repayments, the Stability Pool, savings). Users never call it.
func Move(cur realm, from, to address, amount uint64) {
	path, _ := callingBranch(cur)
	if amount == 0 {
		return
	}
	if !ownedBy(path, from) {
		panic(ErrNotOwnIMD)
	}
	if amount > maxAmount || ledger.Transfer(from, to, int64(amount)) != nil {
		panic(ErrInsufficientIMD)
	}
}

// --- user calls -----------------------------------------------------------

func Transfer(cur realm, to address, amount uint64) {
	noSend(cur)
	if amount == 0 {
		panic(ErrAmountZero)
	}
	if amount > maxAmount || ledger.Transfer(cur.Previous().Address(), to, int64(amount)) != nil {
		panic(ErrInsufficientIMD)
	}
}

func Approve(cur realm, spender address, amount uint64) {
	noSend(cur)
	if amount > maxAmount || ledger.Approve(cur.Previous().Address(), spender, int64(amount)) != nil {
		panic(ErrMath)
	}
}

func TransferFrom(cur realm, from, to address, amount uint64) {
	noSend(cur)
	if amount == 0 {
		panic(ErrAmountZero)
	}
	if amount > maxAmount || ledger.TransferFrom(from, cur.Previous().Address(), to, int64(amount)) != nil {
		panic(ErrInsufficientIMD)
	}
}

// --- council --------------------------------------------------------------

func CouncilSigners() []address { return board.Signers() }

func requireSigner(who address) {
	if !board.IsSigner(who) {
		panic(ErrNotSigner)
	}
}

func ProposeChange(cur realm, key string, path string, addr address, value uint64) uint64 {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	validate(key, path, addr, value)
	// A branch path travels in the proposal as its package address plus the
	// path itself in the event, so signers can check what they approve.
	id := board.Propose(who, key+"|"+path, value, addr, runtime.ChainHeight())
	chain.Emit("imd_council_propose", "id", u(id), "by", string(who), "key", key, "path", path, "addr", string(addr), "value", u(value))
	return id
}

func ApproveChange(cur realm, id uint64) {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	board.Approve(who, id, runtime.ChainHeight())
}

func CancelChange(cur realm, id uint64) {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	board.Cancel(who, id, runtime.ChainHeight())
}

func ExecuteChange(cur realm, id uint64) {
	noSend(cur)
	requireSigner(cur.Previous().Address())
	p, ok := board.Get(id)
	if !ok {
		panic(ErrNoProposal)
	}
	key, path := splitKey(p.Key)
	validate(key, path, p.Addr, p.Value)
	board.Take(id, runtime.ChainHeight(), delayFor(key, path, p.Value), ExecutionWindowBlocks)
	switch key {
	case KeyAddBranch, KeyAllowMinting:
		branches.Set(path, true)
	case KeyCeiling:
		ceilings.Set(path, p.Value)
	case KeyStopMinting:
		branches.Set(path, false)
	case KeyAddSigner:
		board.AddSigner(p.Addr, runtime.ChainHeight())
	case KeyRemoveSigner:
		board.RemoveSigner(p.Addr, runtime.ChainHeight())
	case KeyThreshold:
		board.SetThreshold(int(p.Value), runtime.ChainHeight())
	}
	chain.Emit("imd_council_execute", "id", u(id), "key", key, "path", path, "addr", string(p.Addr), "value", u(p.Value))
}

// Stopping a branch's minting, lowering a ceiling or removing a signer
// applies at once; everything else waits 48 hours.
func delayFor(key, path string, value uint64) int64 {
	if key == KeyStopMinting || key == KeyRemoveSigner {
		return 0
	}
	if key == KeyCeiling && value <= Ceiling(path) {
		return 0
	}
	return ChangeDelayBlocks
}

func validate(key, path string, addr address, value uint64) {
	switch key {
	case KeyAddBranch:
		if len(path) < 12 || path[:12] != "gno.land/r/g" {
			panic(ErrBadSetting)
		}
		if ok, _ := IsBranch(path); ok {
			panic(ErrBadSetting)
		}
	case KeyStopMinting, KeyAllowMinting:
		if ok, _ := IsBranch(path); !ok {
			panic(ErrBadSetting)
		}
	case KeyCeiling:
		if ok, _ := IsBranch(path); !ok || value > maxAmount {
			panic(ErrBadSetting)
		}
	case KeyAddSigner:
		if addr == "" || !addr.IsValid() {
			panic(ErrBadSetting)
		}
	case KeyRemoveSigner:
		requireSigner(addr)
	case KeyThreshold:
		if value < CouncilThreshold || value > uint64(len(board.Signers())) {
			panic(ErrBadSetting)
		}
	default:
		panic(ErrBadSetting)
	}
}

func splitKey(k string) (string, string) {
	for i := 0; i < len(k); i++ {
		if k[i] == '|' {
			return k[:i], k[i+1:]
		}
	}
	return k, ""
}

func u(n uint64) string { return strconv.FormatUint(n, 10) }

func Render(path string) string {
	if path != "" {
		who := address(path)
		if !who.IsValid() {
			return "# IMD\n\nNot an address."
		}
		return "# IMD\n\nBalance of " + string(who) + " (micro-IMD): " + u(BalanceOf(who))
	}
	out := "# IMD, the Imara Dollar\n\nTotal supply (micro-IMD): " + u(TotalSupply()) + ". Decimals: 6.\n\nBranches:"
	branches.Iterate("", "", func(k string, v any) bool {
		mint := "may mint"
		if !v.(bool) {
			mint = "minting stopped; repay and moves only"
		}
		out += "\n- " + k + " (" + mint + "; ceiling " + u(Ceiling(k)) + ", outstanding " + u(Outstanding(k)) + " micro-IMD)"
		return false
	})
	out += "\n\nOnly a registered branch can mint, and only up to its ceiling. A branch can burn or move only the IMD of the person signing the transaction or of its own accounts. The team council (2 of 3 keys) can add a branch or raise a ceiling after a 48-hour wait, and stop a branch minting or lower a ceiling at once. Unaudited."
	return out
}
