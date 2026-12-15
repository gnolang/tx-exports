package flick

import (
	"chain"
	"strconv"
	"strings"
)

// The admin tunes limits within the hard caps, pauses new deposits and
// manages attesters. The admin can never move anyone's funds, and can never
// stop claims, cancels or refunds. The admin cannot be an attester, and new
// attesters only become active 2 days after being announced (except during
// the first 3 days after deployment, to set up the bot).

func assertAdmin(cur realm) {
	rejectSession()
	if cur.Previous().Address() != admin {
		panic("only the admin can do this")
	}
}

// SetPaused stops (or resumes) new money entering: CreateLink, SendToHandle
// and Pay. ClaimLink, ClaimPending, Bind, Rebind, Cancel and Refund keep
// working.
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("Paused", "paused", strconv.FormatBool(p))
}

// AddAttester allows addr to call Bind, after a 2-day delay (immediately
// during the first 3 days after deployment). Returns the activation time.
func AddAttester(cur realm, addr address) int64 {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	if addr == admin || addr == pendingAdmin {
		panic("the admin cannot be an attester")
	}
	if attesters.Has(addr.String()) {
		panic("already an attester")
	}
	activeAt := now()
	if activeAt-deployedAt >= bootstrapPeriod {
		activeAt += attesterDelay
	}
	attesters.Set(addr.String(), activeAt)
	chain.Emit("AttesterAdded", "address", addr.String(), "activeAt", itoa(activeAt))
	return activeAt
}

// RemoveAttester revokes addr's right to call Bind.
func RemoveAttester(cur realm, addr address) {
	assertAdmin(cur)
	if _, removed := attesters.Remove(addr.String()); !removed {
		panic("not an attester")
	}
	chain.Emit("AttesterRemoved", "address", addr.String())
}

// TransferAdmin proposes a new admin; it takes effect when that address
// calls AcceptAdmin. Proposing the current admin cancels a pending proposal.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic("invalid address")
	}
	if attesters.Has(newAdmin.String()) {
		panic("an attester cannot become admin")
	}
	if newAdmin == admin {
		pendingAdmin = ""
		return
	}
	pendingAdmin = newAdmin
	chain.Emit("AdminProposed", "admin", newAdmin.String())
}

// AcceptAdmin completes a TransferAdmin; only the proposed address may call it.
func AcceptAdmin(cur realm) {
	rejectSession()
	if pendingAdmin == "" || cur.Previous().Address() != pendingAdmin {
		panic("only the proposed admin can accept")
	}
	if attesters.Has(pendingAdmin.String()) {
		panic("an attester cannot become admin")
	}
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("AdminTransferred", "admin", admin.String())
}

// RevokeBinding removes a binding made by an attester that has since been
// removed (i.e. a suspected compromised key), if the binding is less than 7
// days old. The handle becomes unbound again; nothing is paid to anyone.
func RevokeBinding(cur realm, handle string) {
	assertAdmin(cur)
	b, bound := getBinding(handle)
	if !bound {
		panic("handle is not bound")
	}
	if attesters.Has(b.Attester.String()) {
		panic("remove the attester that made this binding first")
	}
	if !onProbation(b) {
		panic("binding is older than 7 days")
	}
	bindings.remove(handle)
	chain.Emit("BindingRevoked", "handle", handle, "address", b.Addr.String())
}

// SetAppURL sets the web app link shown on the realm page. https only.
func SetAppURL(cur realm, url string) {
	assertAdmin(cur)
	if url != "" {
		if !strings.HasPrefix(url, "https://") || len(url) > 100 {
			panic("app url must be https and at most 100 bytes")
		}
		for i := 0; i < len(url); i++ {
			c := url[i]
			ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
				strings.IndexByte("-._~:/", c) >= 0
			if !ok {
				panic("app url contains unsupported characters")
			}
		}
	}
	appURL = url
}

// SetLimit changes one limit. Names: max_amount, min_amount, min_fee,
// default_expiry_hours, max_expiry_hours, max_pending_per_handle,
// bind_daily_cap, binding_daily_cap, binds_per_day. Values are ugnot, hours
// or (binds_per_day) a count, and can never exceed the hard caps. max_amount
// must stay at or below both daily caps.
func SetLimit(cur realm, name string, value int64) {
	assertAdmin(cur)
	l := limits
	switch name {
	case "max_amount":
		if value < l.MinAmount || value > capMaxAmount {
			panic("max_amount out of range")
		}
		if value > l.BindingDailyCap || value > l.BindDailyCap {
			panic("max_amount must not exceed binding_daily_cap or bind_daily_cap")
		}
		l.MaxAmount = value
	case "min_amount":
		if value < 1 || value > l.MaxAmount {
			panic("min_amount out of range")
		}
		l.MinAmount = value
	case "min_fee":
		if value < 0 || value > capMinFee {
			panic("min_fee out of range")
		}
		l.MinFee = value
	case "default_expiry_hours":
		if value < 1 || value > l.MaxExpiryHours {
			panic("default_expiry_hours out of range")
		}
		l.DefaultExpiryHours = value
	case "max_expiry_hours":
		if value < l.DefaultExpiryHours || value > capExpiryHours {
			panic("max_expiry_hours out of range")
		}
		l.MaxExpiryHours = value
	case "max_pending_per_handle":
		if value < 1 || value > capPendingPerHandle {
			panic("max_pending_per_handle out of range")
		}
		l.MaxPendingPerHandle = value
	case "binds_per_day":
		if value < 1 || value > capBindsPerDay {
			panic("binds_per_day out of range")
		}
		l.BindsPerDay = value
	case "binding_daily_cap":
		if value < l.MaxAmount || value > capBindingDaily {
			panic("binding_daily_cap out of range (at least max_amount)")
		}
		l.BindingDailyCap = value
	case "bind_daily_cap":
		if value < l.MaxAmount || value > capBindDaily {
			panic("bind_daily_cap out of range (at least max_amount)")
		}
		l.BindDailyCap = value
	default:
		panic("unknown limit: " + name)
	}
	limits = l
	chain.Emit("LimitSet", "name", name, "value", strconv.FormatInt(value, 10))
}
