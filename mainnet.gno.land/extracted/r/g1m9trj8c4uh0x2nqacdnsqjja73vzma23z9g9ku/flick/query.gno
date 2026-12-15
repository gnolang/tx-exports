package flick

import (
	"strconv"
	"strings"
)

// Read-only views for the web app and the bot (vm/qeval). Each returns a JSON
// string; lookups of a single missing item return "".

func envelopeJSON(env *Envelope) string {
	return `{"id":` + itoa(env.ID) +
		`,"kind":` + jsonStr(env.Kind) +
		`,"sender":` + jsonStr(env.Sender.String()) +
		`,"amount":` + itoa(env.Amount) +
		`,"fee":` + itoa(env.Fee) +
		`,"created":` + itoa(env.Created) +
		`,"expires":` + itoa(env.Expires) +
		`,"expired":` + strconv.FormatBool(now() >= env.Expires) +
		`,"key":` + jsonStr(env.Key) +
		`,"memo":` + jsonStr(env.Memo) + `}`
}

// EnvelopeOf returns envelope `id`, or "" if it no longer exists.
func EnvelopeOf(id int64) string {
	env := getEnvelope(id)
	if env == nil {
		return ""
	}
	return envelopeJSON(env)
}

// EnvelopesBy lists the open envelopes created by sender (at most 100),
// newest first.
func EnvelopesBy(sender address) string {
	out := []string{}
	if v, ok := senders.get(sender.String()); ok {
		ids := decodeIDs(v)
		for i := len(ids) - 1; i >= 0; i-- {
			if env := getEnvelope(ids[i]); env != nil {
				out = append(out, envelopeJSON(env))
			}
		}
	}
	return "[" + strings.Join(out, ",") + "]"
}

// IntentStatus tells the bot what happened to one of its intents, sent by
// sender (intent ids are unique per sender, so nobody can squat them).
func IntentStatus(sender address, intentID string) string {
	v, ok := intents.get(intentKey(sender, intentID))
	if !ok {
		return ""
	}
	in := decodeIntent(v)
	return `{"sender":` + jsonStr(in.Sender.String()) +
		`,"handle":` + jsonStr(in.Handle) +
		`,"amount":` + itoa(in.Amount) +
		`,"envelope":` + itoa(in.EnvelopeID) +
		`,"direct":` + strconv.FormatBool(in.EnvelopeID == 0) +
		`,"at":` + itoa(in.At) + `}`
}

// AddressOf returns the address bound to a handle, or "".
func AddressOf(handle string) string {
	b, ok := getBinding(handle)
	if !ok {
		return ""
	}
	return b.Addr.String()
}

// BindingOf returns a handle's binding with when and by whom it was made;
// "probation" is true while payouts to it count toward the daily caps.
func BindingOf(handle string) string {
	b, ok := getBinding(handle)
	if !ok {
		return ""
	}
	return `{"address":` + jsonStr(b.Addr.String()) +
		`,"boundAt":` + itoa(b.BoundAt) +
		`,"attester":` + jsonStr(b.Attester.String()) +
		`,"probation":` + strconv.FormatBool(onProbation(b)) + `}`
}

// PendingOf returns what is waiting for a handle.
func PendingOf(handle string) string {
	pl := getPending(handle)
	if pl == nil {
		return `{"count":0,"total":0,"ids":[]}`
	}
	ids := []string{}
	for _, id := range pl.IDs {
		ids = append(ids, itoa(id))
	}
	return `{"count":` + strconv.Itoa(len(pl.IDs)) +
		`,"total":` + itoa(pl.Total) +
		`,"ids":[` + strings.Join(ids, ",") + `]}`
}

// PayStatus returns the payments recorded for (to, ref).
func PayStatus(to address, ref string) string {
	v, ok := payments.get(to.String() + "/" + ref)
	if !ok {
		return ""
	}
	p := decodePayment(v)
	return `{"total":` + itoa(p.Total) +
		`,"count":` + itoa(p.Count) +
		`,"lastPayer":` + jsonStr(p.LastPayer.String()) +
		`,"lastAt":` + itoa(p.LastAt) + `}`
}

// IsAttester reports whether addr may call Bind now.
func IsAttester(addr address) bool {
	return isActiveAttester(addr)
}

// Attesters lists attesters and their activation times.
func Attesters() string {
	out := []string{}
	attesters.Iterate("", "", func(k string, v any) bool {
		out = append(out, `{"address":`+jsonStr(k)+`,"activeAt":`+itoa(v.(int64))+`}`)
		return false
	})
	return "[" + strings.Join(out, ",") + "]"
}

// Config returns the current settings and limits.
func Config() string {
	l := limits
	return `{"admin":` + jsonStr(admin.String()) +
		`,"pendingAdmin":` + jsonStr(pendingAdmin.String()) +
		`,"deployedAt":` + itoa(deployedAt) +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"pkgPath":` + jsonStr(selfPath) +
		`,"appURL":` + jsonStr(appURL) +
		`,"maxAmount":` + itoa(l.MaxAmount) +
		`,"minAmount":` + itoa(l.MinAmount) +
		`,"minFee":` + itoa(l.MinFee) +
		`,"defaultExpiryHours":` + itoa(l.DefaultExpiryHours) +
		`,"maxExpiryHours":` + itoa(l.MaxExpiryHours) +
		`,"maxPendingPerHandle":` + itoa(l.MaxPendingPerHandle) +
		`,"maxPendingCount":` + strconv.Itoa(maxPendingCount) +
		`,"bindDailyCap":` + itoa(l.BindDailyCap) +
		`,"bindingDailyCap":` + itoa(l.BindingDailyCap) +
		`,"bindsPerDay":` + itoa(l.BindsPerDay) +
		`,"bindWindowUsed":` + itoa(currentBindWindowUsed()) + `}`
}

func currentBindWindowUsed() int64 {
	if now()-bindWindowStart >= bindWindow {
		return 0
	}
	return bindWindowTotal
}

// Stats returns the public counters.
func Stats() string {
	return `{"envelopes":` + itoa(statEnvelopes) +
		`,"open":` + strconv.Itoa(envelopes.size()) +
		`,"delivered":` + itoa(statDelivered) +
		`,"deliveries":` + itoa(statDeliveries) +
		`,"senders":` + strconv.Itoa(senders.size()) +
		`,"handles":` + strconv.Itoa(bindings.size()) + `}`
}

// OpenEnvelopes lists up to max (1-50; other values mean 50) open envelopes
// with id > afterID, in id order. Keepers page through it to refund expired envelopes and deliver
// envelopes waiting on handles that are now bound.
func OpenEnvelopes(afterID int64, max int) string {
	if max < 1 || max > maxListed {
		max = maxListed
	}
	if afterID < 0 {
		afterID = 0
	}
	if afterID >= lastID {
		return "[]"
	}
	out := []string{}
	envelopes.each(afterID, func(env *Envelope) bool {
		out = append(out, envelopeJSON(env))
		return len(out) >= max
	})
	return "[" + strings.Join(out, ",") + "]"
}
