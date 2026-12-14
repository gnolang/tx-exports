package pqid

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/pager/v0"
)

// event is one entry of the recent-activity log shown by Render.
type event struct {
	height int64
	action string
	id     string
	caller string
	nonce  uint64
	key    string
}

const (
	maxEvents = 30
	pageSize  = 20 // identities per page; there is no size parameter
	maxRealms = 50 // realms listed on an identity page
)

// The log is a ring of maxEvents cells linked in a cycle, made once. Each
// call overwrites one cell, so logging costs the same however many events
// came before. (It was a slice of up to maxEvents values, rewritten whole on
// every call: about 150 k gas more per entry, 4.4 M at 30 entries, on every
// Register, Rotate and Authorize; see docs/e2e-gnodev.md, "Gas growth".)
type cell struct {
	e    event
	used bool
	next *cell
}

var (
	lastEvent *cell // the cell written last; lastEvent.next is the oldest
	nEvents   int   // events logged so far
)

func newRing(n int) *cell {
	first := &cell{}
	c := first
	for i := 1; i < n; i++ {
		c.next = &cell{}
		c = c.next
	}
	c.next = first
	return c // the last cell, so the first write goes to first
}

func logEvent(action, id, caller string, nonce uint64, key string) {
	lastEvent = lastEvent.next
	lastEvent.e = event{height: runtime.ChainHeight(), action: action, id: id, caller: caller, nonce: nonce, key: key}
	lastEvent.used = true
	nEvents++
}

// recentEvents returns the logged events, newest first.
func recentEvents() []event {
	var out []event
	for c, i := lastEvent.next, 0; i < maxEvents; c, i = c.next, i+1 {
		if c.used {
			out = append(out, c.e)
		}
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out
}

const irreversible = "**Irreversible:** losing the post-quantum key, or revoking it, ends the identity for good. " +
	"No account key, admin or recovery path can bring it back, and whatever a realm holds for it stays where it is.\n\n"

// Render serves "" or "?page=N" (overview, identities 20 per page) and
// "<ID>" (one identity).
func Render(path string) string {
	if path != "" && path[0] != '?' {
		return renderIdentity(path)
	}
	var b strings.Builder
	b.WriteString("# pqid: post-quantum identities for Gno.land\n\n")
	b.WriteString("An identity is an SLH-DSA (FIPS 205) public key with a stable ID: either a Gno.land address ")
	b.WriteString("that bound the key with its account key once (`Bind`), or a standalone `pq1...` ID derived ")
	b.WriteString("from the first key (`Register`, anyone may submit it). After that only the current ")
	b.WriteString("post-quantum key can rotate or revoke the identity, or authorise an action in a realm that ")
	b.WriteString("calls `Authorize`. Not audited.\n\n")
	b.WriteString(irreversible)

	b.WriteString("## Totals\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| address-bound identities | " + strconv.Itoa(nAddress) + " |\n")
	b.WriteString("| standalone identities | " + strconv.Itoa(nStandalone) + " |\n")
	b.WriteString("| active | " + strconv.Itoa(nActive) + " |\n")
	b.WriteString("| rotations | " + strconv.Itoa(nRotations) + " |\n")
	b.WriteString("| revocations | " + strconv.Itoa(nRevocations) + " |\n")
	b.WriteString("| authorizations | " + strconv.FormatUint(nAuthorizations, 10) + " |\n\n")

	b.WriteString("## Identities\n\n")
	p := pager.NewPager(records, pageSize, false)
	p.SizeQueryParam = "" // fixed page size, so a page is always bounded
	page, err := p.GetPageByPath(path)
	if err != nil {
		page = p.GetPage(1)
	}
	if len(page.Items) == 0 {
		b.WriteString("None on this page.\n\n")
	} else {
		b.WriteString("| ID (abbreviated; the link has the full ID) | kind | status | epoch | key ID |\n|---|---|---|---|---|\n")
		for _, it := range page.Items {
			rec := it.Value.(*record)
			b.WriteString("| [" + ShortID(it.Key) + "](" + webPath(it.Key) + ") | " + rec.kind + " | " + Status(it.Key) +
				" | " + strconv.FormatUint(rec.epoch, 10) + " | `" + KeyID(rec.pk) + "` |\n")
		}
		b.WriteString("\n" + page.Picker(path) + "\n\n")
	}

	b.WriteString("## Recent activity\n\n")
	writeEvents(&b, "")

	b.WriteString("## Signed message format\n\n")
	b.WriteString("Signature: SLH-DSA pure `slh_sign` with context string `" + Context + "`, parameter set ")
	b.WriteString("`" + ParamSHA2128s + "` (7,856-byte signatures) or `" + ParamSHA2128f + "` (17,088 bytes). ")
	b.WriteString("Message (`lp(x)` = 4-byte big-endian length, then x):\n\n")
	b.WriteString("    lp(chain ID) || lp(\"" + selfPath + "\") || lp(action) || lp(caller realm)\n")
	b.WriteString("    || lp(ID) || u64be(epoch) || key ID (32 bytes) || u64be(nonce)\n")
	b.WriteString("    || u64be(deadline) || lp(payload)\n\n")
	b.WriteString("The epoch is the identity's number of rotations and the key ID is SHA-256 of its current public ")
	b.WriteString("key, so no signature made before a rotation is accepted after it. The deadline is the last block ")
	b.WriteString("height at which the signature is accepted, at most " + strconv.Itoa(MaxDeadlineWindow) +
		" blocks after the height at which it is used.\n\n")
	b.WriteString("| action | caller realm | epoch, key ID | nonce | payload | signed by |\n|---|---|---|---|---|---|\n")
	b.WriteString("| `bind`, `register` | empty | 0, the new key | 0 | lp(parameter set) \\|\\| public key | the new key |\n")
	b.WriteString("| `rotate` | empty | current | registry counter | lp(new parameter set) \\|\\| new public key | the current key |\n")
	b.WriteString("| `rotate-new` | empty | current | registry counter | same as `rotate` | the new key |\n")
	b.WriteString("| `revoke` | empty | current | registry counter | empty | the current key |\n")
	b.WriteString("| `authorize` | path of the realm calling `Authorize` | current | that realm's nonce for the ID | chosen by that realm | the current key |\n\n")
	b.WriteString("Chain ID here: `" + runtime.ChainID() + "`. Do not build the message by hand: query ")
	b.WriteString("`DigestBind`, `DigestRegister`, `DigestRotate`, `DigestRotateNew`, `DigestRevoke` or ")
	b.WriteString("`DigestAuthorize` with `vm/qeval`; they return it in base64 with the current nonce.\n\n")

	b.WriteString("## Measured gas\n\n")
	b.WriteString(gasNotes)
	return b.String()
}

// gasNotes records measurements from local gnodev runs (Gno v1.8.1); see
// docs/e2e-gnodev.md in the source repository. They are not live values.
const gasNotes = `GAS USED reported by gnokey on a local gnodev chain (Gno v1.8.1), SLH-DSA-SHA2-128s keys. ` +
	`It moves by a few million between keys and signatures, because WOTS+ chain lengths depend on the signed values. ` +
	`One SLH-DSA-SHA2-128s verification is about 39 M of it; a 128f verification about 110 M (gno test). ` +
	"See docs/e2e-gnodev.md in the source repository for the measured transactions.\n"

func renderIdentity(id string) string {
	rec, ok := records.Get(id).(*record)
	if !ok {
		// Only an ID that exists is echoed into the page.
		return "# pqid\n\nNo such identity. Use `:<g1... address or pq1... ID>`.\n"
	}
	var b strings.Builder
	b.WriteString("# pqid: " + id + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| kind | " + rec.kind + " |\n")
	b.WriteString("| status | " + Status(id) + " |\n")
	b.WriteString("| parameter set | " + rec.paramSet + " |\n")
	b.WriteString("| key ID | `" + KeyID(rec.pk) + "` |\n")
	b.WriteString("| public key (base64) | `" + encodeB64(rec.pk) + "` |\n")
	b.WriteString("| epoch (rotations) | " + strconv.FormatUint(rec.epoch, 10) + " |\n")
	b.WriteString("| current key active since height | " + strconv.FormatInt(rec.keySince, 10) + " |\n")
	b.WriteString("| registry nonce (rotate, revoke) | " + strconv.FormatUint(rec.nonce, 10) + " |\n")
	b.WriteString("| created at height | " + strconv.FormatInt(rec.createdAt, 10) + " |\n")
	b.WriteString("| last change at height | " + strconv.FormatInt(rec.updatedAt, 10) + " |\n")
	b.WriteString("| authorizations | " + strconv.FormatUint(rec.uses, 10) + " |\n\n")
	b.WriteString(irreversible)

	b.WriteString("## Next nonce per realm\n\n")
	if rec.realms.Size() == 0 {
		b.WriteString("No realm has used this identity yet (every realm starts at 0).\n\n")
	} else {
		b.WriteString("| realm | next nonce |\n|---|---|\n")
		rec.realms.IterateByOffset(0, maxRealms, func(k string, v any) bool {
			b.WriteString("| `" + k + "` | " + strconv.FormatUint(v.(uint64), 10) + " |\n")
			return false
		})
		if rec.realms.Size() > maxRealms {
			b.WriteString("\nFirst " + strconv.Itoa(maxRealms) + " of " + strconv.Itoa(rec.realms.Size()) +
				" realms; query `RealmNonceOf` for the others.\n")
		}
		b.WriteString("\n")
	}
	if rec.keys != nil {
		b.WriteString("## Earlier keys\n\n")
		b.WriteString("Every key this identity held before, so signatures made at those epochs can still be ")
		b.WriteString("re-verified (`KeyAt`, `AuthorizedMessage`).\n\n")
		b.WriteString("| epoch | parameter set | key ID | public key (base64) | active from height |\n|---|---|---|---|---|\n")
		rec.keys.ReverseIterateByOffset(0, maxRealms, func(k string, v any) bool {
			pk := v.(*pastKey)
			e, _ := strconv.Atoi(k)
			b.WriteString("| " + strconv.Itoa(e) + " | " + pk.paramSet + " | `" + KeyID(pk.pk) + "` | `" +
				encodeB64(pk.pk) + "` | " + strconv.FormatInt(pk.since, 10) + " |\n")
			return false
		})
		if rec.keys.Size() > maxRealms {
			b.WriteString("\nLatest " + strconv.Itoa(maxRealms) + " of " + strconv.Itoa(rec.keys.Size()) +
				" earlier keys; query `KeyAt` for the others.\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Recent activity\n\n")
	writeEvents(&b, id)
	return b.String()
}

func writeEvents(b *strings.Builder, only string) {
	n := 0
	for _, e := range recentEvents() {
		if only != "" && e.id != only {
			continue
		}
		if n == 0 {
			b.WriteString("| height | action | ID | realm | nonce | key ID |\n|---|---|---|---|---|---|\n")
		}
		n++
		realmCol := "-"
		if e.caller != "" {
			realmCol = "`" + e.caller + "`"
		}
		b.WriteString("| " + strconv.FormatInt(e.height, 10) + " | " + e.action + " | [" + ShortID(e.id) + "](" +
			webPath(e.id) + ") | " + realmCol + " | " + strconv.FormatUint(e.nonce, 10) + " | `" + e.key + "` |\n")
	}
	if n == 0 {
		b.WriteString("None yet.\n")
	}
	b.WriteString("\n")
}

// webPath returns the gnoweb link to this realm's page for one identity,
// e.g. /r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid:g1....
func webPath(id string) string {
	return strings.TrimPrefix(selfPath, runtime.ChainDomain()) + ":" + id
}
