package pactora

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

type organization struct {
	mode      string
	scope     string
	revision  int
	wallets   avl.Tree
	owner     string
	nextOwner string
	recovery  string
}

type proposal struct {
	org    string
	actor  string
	ref    string
	digest string
	option string
}

type receiving struct {
	digest       string
	actor        string
	acknowledged bool
	contest      string
}

type discrepancy struct {
	digest    string
	lastOrg   string
	lastActor string
	responded bool
	resolved  bool
	pending   *proposal
	receipt   string
}

type purchase struct {
	buyer          string
	supplier       string
	creator        string
	status         string
	revision       int
	version        int
	versions       map[int]string
	amendment      *proposal
	terminal       *proposal
	receipts       avl.Tree
	receiptCount   int
	unacknowledged int
	cases          avl.Tree
	open           int
}

var organizations avl.Tree
var purchases avl.Tree
var proofs avl.Tree

func require(ok bool, reason string) {
	if !ok {
		panic(reason)
	}
}

func hexOf(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for i := 0; i < n; i++ {
		b := s[i]
		if !(b >= '0' && b <= '9' || b >= 'a' && b <= 'f') {
			return false
		}
	}
	return true
}

func walletShape(s string) bool {
	if len(s) != 40 || !strings.HasPrefix(s, "g1") {
		return false
	}
	for i := 2; i < len(s); i++ {
		if !strings.Contains("qpzry9x8gf2tvdw0s3jn54khce6mua7l", s[i:i+1]) {
			return false
		}
	}
	return true
}

func orgKey(s string) bool {
	return len(s) == 73 && s[40] == '_' && walletShape(s[:40]) && hexOf(s[41:], 32)
}

func orderKey(s string) bool {
	return len(s) == 106 && s[73] == '_' && orgKey(s[:73]) && hexOf(s[74:], 32)
}

func orgOf(key string) *organization {
	v := organizations.Get(key)
	if v == nil {
		return nil
	}
	return v.(*organization)
}

func purchaseOf(key string) *purchase {
	v := purchases.Get(key)
	if v == nil {
		return nil
	}
	return v.(*purchase)
}

func roleOf(org *organization, actor string) string {
	if org == nil {
		return ""
	}
	v := org.wallets.Get(actor)
	if v == nil {
		return ""
	}
	return v.(string)
}

// Proof is a primitive copy of the immutable operation receipt.
func Proof(actor, op string) string {
	if !walletShape(actor) || !hexOf(op, 32) {
		return ""
	}
	v := proofs.Get(actor + "/" + op)
	if v == nil {
		return ""
	}
	return v.(string)
}

func WalletRole(org, wallet string) string {
	if !orgKey(org) || !walletShape(wallet) {
		return ""
	}
	return roleOf(orgOf(org), wallet)
}

func OrganizationSnapshot(key string) string {
	if !orgKey(key) {
		return ""
	}
	o := orgOf(key)
	if o == nil {
		return ""
	}
	return strings.Join([]string{strconv.Itoa(o.revision), o.mode, o.scope, o.owner, o.nextOwner, o.recovery, strconv.Itoa(o.wallets.Size())}, "|")
}

func Snapshot(key string) string {
	if !orderKey(key) {
		return ""
	}
	o := purchaseOf(key)
	if o == nil {
		return ""
	}
	return strings.Join([]string{o.status, strconv.Itoa(o.revision), strconv.Itoa(o.version), o.versions[o.version], strconv.Itoa(o.unacknowledged), strconv.Itoa(o.open)}, "|")
}

func Version(key string, version int) string {
	if !orderKey(key) {
		return ""
	}
	o := purchaseOf(key)
	if o == nil {
		return ""
	}
	return o.versions[version]
}

func Render(_ string) string {
	return "# Pactora\n\nWallet-authorised purchase commitments and acknowledgements. This realm does not certify delivery or process payments."
}

// Apply is the only mutating public interface. revision is the expected prior
// state revision, not the agreement version. op is scoped to the actual actor.
func Apply(cur realm, op, kind, org, target, ref string, revision int, digest, option string, deadline int64) {
	require(cur.IsCurrent(), "not the current realm")
	prev := cur.Previous()
	require(prev.IsUserCall(), "direct wallet MsgCall required")
	actor := prev.Address().String()
	require(walletShape(actor) && hexOf(op, 32) && revision >= 0 && revision < 1000000, "invalid operation")
	now := time.Now().Unix()
	require(deadline > now && deadline <= now+3600, "operation deadline elapsed or too far ahead")
	require(len(kind) <= 24 && len(org) <= 73 && len(target) <= 106 && len(ref) <= 73 && len(option) <= 32, "invalid argument length")
	require(digest == "" || hexOf(digest, 64), "invalid commitment")
	require(Proof(actor, op) == "", "duplicate operation")
	state := ""
	switch kind {
	case "link":
		require(org == "" && target == "" && ref == "" && revision == 0 && digest == "" && option == "", "invalid wallet challenge")
	case "register":
		require(orgKey(org) && org[:40] == actor && orgOf(org) == nil, "invalid organization ownership")
		require(ref == "" && revision == 0 && digest == "", "invalid registration")
		require(option == "buyer" || option == "supplier" || option == "both", "invalid organization mode")
		require(target == "" || option == "supplier" && orderKey(target), "invalid supplier scope")
		entry := &organization{mode: option, scope: target, revision: 1, owner: actor}
		entry.wallets.Set(actor, "owner")
		organizations.Set(org, entry)
	case "set_wallet", "promote_supplier", "propose_owner", "cancel_owner", "accept_owner", "set_recovery", "recover_owner":
		require(orgKey(org) && ref == "" && digest == "", "invalid organization operation")
		entry := orgOf(org)
		require(entry != nil && entry.revision == revision, "stale organization revision")
		updateOrganization(entry, actor, kind, target, option)
		entry.revision++
	case "create":
		require(orgKey(org) && orgKey(ref) && orderKey(target) && target[:73] == org && org != ref, "invalid purchase parties")
		require(revision == 0 && digest != "" && option == "" && purchaseOf(target) == nil, "invalid purchase creation")
		buyer, supplier := orgOf(org), orgOf(ref)
		require(buyer != nil && buyer.mode != "supplier" && supplier != nil && supplier.mode != "buyer", "organizations not eligible")
		require(supplier.scope == "" || supplier.scope == target, "supplier scope mismatch")
		require(can(roleOf(buyer, actor), true, kind), "wallet permission denied")
		o := &purchase{buyer: org, supplier: ref, creator: actor, status: "PENDING_SUPPLIER", revision: 1, versions: map[int]string{1: digest}, version: 1}
		purchases.Set(target, o)
		state = o.status
	default:
		require(orgKey(org) && orderKey(target), "invalid purchase operation")
		o := purchaseOf(target)
		require(o != nil && (org == o.buyer || org == o.supplier), "not a purchase party")
		require(o.revision == revision, "stale purchase revision")
		require(can(roleOf(orgOf(org), actor), org == o.buyer, kind), "wallet permission denied")
		transition(o, kind, org, actor, ref, digest, option)
		o.revision++
		state = o.status
	}
	value := strings.Join([]string{"p2", actor, op, kind, org, target, ref, strconv.Itoa(revision), digest, option, strconv.FormatInt(deadline, 10), state}, "|")
	proofs.Set(actor+"/"+op, value)
	chain.Emit("PactoraOperation", "receipt", value)
}

func delegationRole(role string) bool { return role == "supplier_operator" || role == "auditor" }

func updateOrganization(o *organization, actor, kind, target, option string) {
	if kind == "accept_owner" || kind == "recover_owner" {
		allowed := o.nextOwner
		if kind == "recover_owner" {
			allowed = o.recovery
		}
		require(actor == allowed && target == "" && option == "", "designated owner wallet required")
		o.wallets.Remove(o.owner)
		o.wallets.Set(actor, "owner")
		o.owner, o.nextOwner, o.recovery = actor, "", ""
		return
	}
	if kind == "set_wallet" {
		current := roleOf(o, target)
		delegated := o.mode != "buyer" && roleOf(o, actor) == "supplier_admin" &&
			(current == "" || delegationRole(current)) && (option == "none" || delegationRole(option))
		require(actor == o.owner || delegated, "wallet management permission denied")
		require(walletShape(target) && target != actor && target != o.owner && target != o.recovery && target != o.nextOwner, "invalid target wallet")
		switch option {
		case "admin", "purchasing", "receiver", "finance", "supplier_admin", "supplier_operator", "auditor":
			o.wallets.Set(target, option)
		case "none":
			require(current != "", "wallet not authorized")
			o.wallets.Remove(target)
		default:
			panic("invalid wallet role")
		}
		return
	}
	require(actor == o.owner && option == "", "owner wallet required")
	switch kind {
	case "promote_supplier":
		require(target == "" && o.scope != "", "organization is not scoped")
		o.scope = ""
	case "propose_owner":
		require(walletShape(target) && target != actor && target != o.recovery && o.nextOwner == "", "invalid owner candidate")
		o.nextOwner = target
	case "cancel_owner":
		require(target == "" && o.nextOwner != "", "no pending owner")
		o.nextOwner = ""
	case "set_recovery":
		require(target == "" || walletShape(target) && target != o.nextOwner && roleOf(o, target) == "", "invalid recovery wallet")
		o.recovery = target
	default:
		panic("unsupported organization operation")
	}
}

func can(role string, buyer bool, kind string) bool {
	switch kind {
	case "create", "cancel_offer":
		return buyer && (role == "owner" || role == "admin" || role == "purchasing")
	case "accept", "decline", "ack_receipt", "contest_receipt":
		return !buyer && (role == "owner" || role == "admin" || role == "supplier_admin" || role == "supplier_operator")
	case "receive":
		return buyer && (role == "owner" || role == "admin" || role == "receiver")
	case "amend", "accept_amendment", "reject_amendment", "close_propose", "close_accept", "close_reject", "cancel_propose", "cancel_accept", "cancel_reject":
		return role == "owner" || role == "admin" || (buyer && role == "purchasing") || (!buyer && (role == "supplier_admin" || role == "supplier_operator"))
	case "raise", "respond", "resolve_propose", "resolve_accept", "resolve_reject":
		return role == "owner" || role == "admin" || (buyer && (role == "finance" || role == "purchasing")) || (!buyer && (role == "supplier_admin" || role == "supplier_operator"))
	}
	return false
}

func other(p *proposal, org, actor string) bool {
	return p != nil && p.org != org && p.actor != actor
}

func transition(o *purchase, kind, org, actor, ref, digest, option string) {
	require(o.status == "PENDING_SUPPLIER" || o.status == "AMENDMENT_PENDING" || o.status == "ACCEPTED", "purchase is final")
	if o.amendment != nil {
		require(kind == "accept_amendment" || kind == "reject_amendment", "amendment pending")
	}
	if o.terminal != nil {
		require(kind == "close_accept" || kind == "close_reject" || kind == "cancel_accept" || kind == "cancel_reject", "closure or cancellation pending")
	}
	noPayload := ref == "" && digest == "" && option == ""
	switch kind {
	case "accept", "decline", "cancel_offer":
		require(o.status == "PENDING_SUPPLIER" && noPayload && (kind == "cancel_offer" || actor != o.creator), "offer cannot be decided")
		switch kind {
		case "accept":
			o.status = "ACCEPTED"
		case "decline":
			o.status = "DECLINED"
		case "cancel_offer":
			o.status = "CANCELLED"
		}
	case "amend":
		require(o.status == "PENDING_SUPPLIER" || o.status == "ACCEPTED", "invalid amendment state")
		require(o.receiptCount == 0 && o.open == 0 && ref == "" && digest != "" && option == "", "invalid amendment")
		o.amendment = &proposal{org: org, actor: actor, digest: digest, option: o.status}
		o.status = "AMENDMENT_PENDING"
	case "accept_amendment", "reject_amendment":
		p := o.amendment
		require(other(p, org, actor) && ref == "" && digest == p.digest && option == "", "counterparty amendment decision required")
		o.status = p.option
		if kind == "accept_amendment" {
			o.version++
			o.versions[o.version] = p.digest
			o.status = "ACCEPTED"
		}
		o.amendment = nil
	case "receive":
		require(o.status == "ACCEPTED" && hexOf(ref, 32) && digest != "" && option == "", "invalid receiving report")
		existing := o.receipts.Get(ref)
		require(existing == nil, "duplicate receiving report")
		o.receipts.Set(ref, &receiving{digest: digest, actor: actor})
		o.receiptCount++
		o.unacknowledged++
	case "ack_receipt":
		require(o.status == "ACCEPTED" && hexOf(ref, 32) && option == "", "invalid receiving acknowledgement")
		v := o.receipts.Get(ref)
		require(v != nil, "unknown receiving report")
		r := v.(*receiving)
		require(!r.acknowledged && r.contest == "" && r.digest == digest && r.actor != actor, "invalid receipt acknowledgement")
		r.acknowledged = true
		o.unacknowledged--
	case "raise", "contest_receipt":
		require(o.status == "ACCEPTED" && hexOf(ref, 32) && digest != "", "invalid discrepancy")
		existing := o.cases.Get(ref)
		require(existing == nil, "duplicate discrepancy")
		if kind == "contest_receipt" {
			require(hexOf(option, 32), "invalid contested receipt reference")
			v := o.receipts.Get(option)
			require(v != nil, "unknown receiving report")
			r := v.(*receiving)
			require(!r.acknowledged && r.contest == "" && r.actor != actor, "receipt cannot be contested")
			r.contest = ref
		} else {
			require(option == "", "invalid discrepancy")
		}
		o.cases.Set(ref, &discrepancy{digest: digest, lastOrg: org, lastActor: actor, receipt: option})
		o.open++
	case "respond", "resolve_propose", "resolve_accept", "resolve_reject":
		require(o.status == "ACCEPTED" && hexOf(ref, 32) && digest != "", "invalid discrepancy action")
		v := o.cases.Get(ref)
		require(v != nil, "unknown discrepancy")
		d := v.(*discrepancy)
		require(!d.resolved, "discrepancy is resolved")
		switch kind {
		case "respond":
			require(option == "" && d.pending == nil && d.lastOrg != org && d.lastActor != actor, "counterparty response required")
			d.lastOrg, d.lastActor, d.responded = org, actor, true
		case "resolve_propose":
			require(d.responded && d.pending == nil && (option == "partial" || option == "final"), "invalid resolution proposal")
			d.pending = &proposal{org: org, actor: actor, digest: digest, option: option}
		case "resolve_accept", "resolve_reject":
			p := d.pending
			require(other(p, org, actor) && digest == p.digest && option == "", "counterparty resolution decision required")
			if kind == "resolve_accept" && p.option == "final" {
				d.resolved = true
				o.open--
				if d.receipt != "" {
					o.unacknowledged--
				}
			}
			d.pending = nil
		}
	case "close_propose", "cancel_propose":
		require(o.status == "ACCEPTED" && o.open == 0 && ref == "" && digest != "", "outstanding discrepancies or invalid closure")
		if kind == "close_propose" {
			require(o.unacknowledged == 0, "receipts must be acknowledged")
			require(option == "waive" || option == "complete" && o.receiptCount > 0, "closure needs receipt or explicit waiver")
		} else {
			require(option == "" && o.receiptCount == 0, "cannot cancel after receiving")
		}
		o.terminal = &proposal{org: org, actor: actor, ref: kind, digest: digest, option: option}
	case "close_accept", "close_reject", "cancel_accept", "cancel_reject":
		p := o.terminal
		prefix := "close_propose"
		if kind == "cancel_accept" || kind == "cancel_reject" {
			prefix = "cancel_propose"
		}
		require(other(p, org, actor) && p.ref == prefix && p.digest == digest && ref == "" && option == "", "counterparty closure decision required")
		if kind == "close_accept" {
			o.status = "COMPLETED"
		}
		if kind == "cancel_accept" {
			o.status = "CANCELLED"
		}
		o.terminal = nil
	default:
		panic("unsupported purchase operation")
	}
}
