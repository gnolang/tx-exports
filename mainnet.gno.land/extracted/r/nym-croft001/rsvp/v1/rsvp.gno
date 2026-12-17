// Package rsvp is a stateful Croft widget realm for on-chain event RSVPs.
// Scoped to (owner, pageID), with capacity caps (T15), deposit-fair attendee
// Cancel (refunds the attendee's storage deposit), and owner check-ins.
//
// RSVP never imports the host realm (zero import cycles).
package rsvp

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

const (
	realmPath        = "gno.land/r/nym-croft001/rsvp/v1"
	croftHostPkgPath = "gno.land/r/nym-croft001/croft/v1"
	DefaultCapacity  = 50
	MaxTitleBytes = 100
	MaxNoteBytes  = 80
	MaxCapacity   = 500
	MaxRenderList = 20
)

// Attendee stores a single RSVP record.
type Attendee struct {
	Addr      address
	Note      string
	Height    int64
	CheckedIn bool
	Anonymous bool // hides address from public rendered attendee list (tx remains on-chain)
}

// Event stores RSVP state for one (owner, pageID) page.
type Event struct {
	Title     string
	Capacity  int
	StartUnix int64 // optional UTC Unix timestamp for countdown display
	Closed    bool
	Attendees avl.Tree // attendee address string -> *Attendee
	Order     []string // attendee addresses in signup order
}

var (
	events          avl.Tree // croftkit.ScopeKey(owner, pageID) -> *Event
	totalRSVPs      int
	uniqueAttendees avl.Tree // attendee address string -> bool
)

// Stats returns aggregate non-owner RSVP interaction counts.
func Stats() (rsvps int, attendees int) {
	return totalRSVPs, uniqueAttendees.Size()
}

// Configure creates or updates an event's title and capacity on the caller's pageID.
func Configure(cur realm, pageID, title string, capacity int) {
	configureEvent(requireUserCaller(cur), pageID, title, capacity)
}

// ConfigureForOwner configures RSVP on (owner, pageID).
// Rejects any non-owner caller outright in simulation (0 gas spent).
func ConfigureForOwner(cur realm, owner address, pageID, title string, capacity int) {
	caller := requireUserCaller(cur)
	if caller != owner {
		panic("unauthorized: only the page owner can configure RSVP on this page")
	}
	configureEvent(caller, pageID, title, capacity)
}

// SyncFromHost auto-configures an event's RSVP from the croft host realm in the
// same PublishCroftfile transaction so events are immediately open for registration.
func SyncFromHost(cur realm, owner address, pageID, fallbackTitle, cfg string) {
	if cur.Previous().PkgPath() != croftHostPkgPath {
		panic("unauthorized: SyncFromHost may only be called by croft host realm")
	}
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	title, capVal, hasCap, err := parseRsvpCfg(cfg)
	if err != nil {
		return
	}
	existing := getEvent(owner, pageID)
	if title == "" {
		if existing != nil && existing.Title != "" {
			title = existing.Title
		} else {
			title = strings.TrimSpace(strings.ReplaceAll(fallbackTitle, "\t", " "))
		}
	}
	if title == "" || croftkit.CheckPrintableSingleLine(title) != nil {
		title = "Event RSVP"
	}
	if len(title) > MaxTitleBytes {
		title = croftkit.EnforceBudget(title, MaxTitleBytes)
	}
	if !hasCap {
		if existing != nil && existing.Capacity > 0 {
			capVal = existing.Capacity
		} else {
			capVal = DefaultCapacity
		}
	} else if existing != nil && capVal < existing.Attendees.Size() {
		// Never panic PublishCroftfile if an existing event already has more attendees than cap=.
		capVal = existing.Capacity
	}
	configureEvent(owner, pageID, title, capVal)
}

func parseRsvpCfg(cfg string) (string, int, bool, error) {
	trimmed := strings.TrimSpace(cfg)
	if trimmed == "" {
		return "", DefaultCapacity, false, nil
	}
	if len(trimmed) > croftkit.MaxSlotCfgBytes {
		return "", 0, false, errors.New("rsvp config too long")
	}
	if err := croftkit.CheckPrintableSingleLine(trimmed); err != nil {
		return "", 0, false, err
	}
	title := ""
	capVal := DefaultCapacity
	hasCap := false
	for _, raw := range strings.Split(trimmed, ";") {
		part := strings.TrimSpace(raw)
		if part == "" {
			continue
		}
		if strings.HasPrefix(part, "cap=") {
			n, err := strconv.Atoi(strings.TrimSpace(strings.TrimPrefix(part, "cap=")))
			if err != nil || n < 1 || n > MaxCapacity {
				return "", 0, false, errors.New("rsvp cap must be a whole number between 1 and " + strconv.Itoa(MaxCapacity))
			}
			capVal = n
			hasCap = true
		} else if strings.HasPrefix(part, "title=") {
			t := strings.TrimSpace(strings.TrimPrefix(part, "title="))
			if len(t) > MaxTitleBytes {
				return "", 0, false, errors.New("rsvp title exceeds " + strconv.Itoa(MaxTitleBytes) + " bytes")
			}
			title = t
		} else {
			return "", 0, false, errors.New("rsvp config accepts optional 'cap=50' and 'title=...' separated by ';'")
		}
	}
	return title, capVal, hasCap, nil
}

func configureEvent(owner address, pageID, title string, capacity int) {
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	t := strings.TrimSpace(title)
	if t == "" {
		panic("event title cannot be empty")
	}
	if len(t) > MaxTitleBytes {
		panic("event title exceeds max size of " + strconv.Itoa(MaxTitleBytes) + " bytes")
	}
	if err := croftkit.CheckPrintableSingleLine(t); err != nil {
		panic("invalid event title: " + err.Error())
	}
	if capacity < 1 || capacity > MaxCapacity {
		panic("capacity must be between 1 and " + strconv.Itoa(MaxCapacity))
	}

	ev := getEvent(owner, pageID)
	if ev == nil {
		events.Set(croftkit.ScopeKey(owner, pageID), &Event{
			Title:    t,
			Capacity: capacity,
		})
		return
	}
	if capacity < ev.Attendees.Size() {
		panic("cannot reduce capacity below current attendee count")
	}
	ev.Title = t
	ev.Capacity = capacity
}

// SetClosed opens or closes RSVP registration on the caller's pageID.
func SetClosed(cur realm, pageID string, closed bool) {
	owner := requireUserCaller(cur)
	ev := getEvent(owner, pageID)
	if ev == nil {
		panic("event not found")
	}
	ev.Closed = closed
}

// SetStartTime sets an optional UTC Unix start timestamp (seconds) for the
// on-render countdown banner (0 clears the countdown). Owner-only.
func SetStartTime(cur realm, pageID string, startUnix int64) {
	owner := requireUserCaller(cur)
	ev := getEvent(owner, pageID)
	if ev == nil {
		panic("event not found")
	}
	if startUnix < 0 {
		panic("startUnix cannot be negative")
	}
	ev.StartUnix = startUnix
}

// Join registers the calling user publicly for (owner, pageID)'s event (T15: enforces capacity).
func Join(cur realm, owner address, pageID, note string) {
	joinInternal(cur, owner, pageID, note, false)
}

// JoinPrivate registers the calling user while hiding their address from the
// rendered attendee list (counts toward seats & capacity; tx sender remains visible on-chain).
func JoinPrivate(cur realm, owner address, pageID, note string) {
	joinInternal(cur, owner, pageID, note, true)
}

func joinInternal(cur realm, owner address, pageID, note string, anonymous bool) {
	attendee := requireUserCaller(cur)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	ev := getEvent(owner, pageID)
	if ev == nil {
		panic("event not found")
	}
	if ev.Closed {
		panic("event RSVP is closed")
	}
	if ev.Attendees.Has(attendee.String()) {
		panic("address has already RSVP'd")
	}
	if ev.Attendees.Size() >= ev.Capacity {
		panic("event is at full capacity")
	}

	n := strings.TrimSpace(note)
	if len(n) > MaxNoteBytes {
		panic("note exceeds max size of " + strconv.Itoa(MaxNoteBytes) + " bytes")
	}
	if n != "" {
		if err := croftkit.CheckPrintableSingleLine(n); err != nil {
			panic("invalid note: " + err.Error())
		}
	}

	ev.Attendees.Set(attendee.String(), &Attendee{
		Addr:      attendee,
		Note:      n,
		Height:    runtime.ChainHeight(),
		Anonymous: anonymous,
	})
	ev.Order = append(ev.Order, attendee.String())
	if attendee != owner {
		totalRSVPs++
		uniqueAttendees.Set(attendee.String(), true)
	}
}

// Cancel deletes the caller's own RSVP record so the attendee receives their
// storage-deposit refund (T15, same fairness invariant as guestbook.Retract).
func Cancel(cur realm, owner address, pageID string) {
	attendee := requireUserCaller(cur)
	ev := getEvent(owner, pageID)
	if ev == nil {
		panic("event not found")
	}
	key := attendee.String()
	if !ev.Attendees.Has(key) {
		panic("caller has not RSVP'd to this event")
	}
	ev.Attendees.Remove(key)
	next := make([]string, 0, len(ev.Order))
	for _, a := range ev.Order {
		if a != key {
			next = append(next, a)
		}
	}
	ev.Order = next
}

// CheckIn marks an RSVP'd attendee as checked in (strictly owner-only, T15).
func CheckIn(cur realm, pageID string, attendee address) {
	owner := requireUserCaller(cur)
	ev := getEvent(owner, pageID)
	if ev == nil {
		panic("event not found")
	}
	raw := ev.Attendees.Get(attendee.String())
	if raw == nil {
		panic("attendee not found")
	}
	raw.(*Attendee).CheckedIn = true
}

// AttendeeCount returns the current number of active RSVPs for (owner, pageID).
func AttendeeCount(owner address, pageID string) int {
	ev := getEvent(owner, pageID)
	if ev == nil {
		return 0
	}
	return ev.Attendees.Size()
}

// IsCheckedIn reports whether attendee has been checked in on (owner, pageID).
func IsCheckedIn(owner address, pageID string, attendee address) bool {
	ev := getEvent(owner, pageID)
	if ev == nil {
		return false
	}
	raw := ev.Attendees.Get(attendee.String())
	if raw == nil {
		return false
	}
	return raw.(*Attendee).CheckedIn
}

// Render renders a standalone view at /r/.../rsvp/v0:<owner>[/<pageID>].
func Render(path string) string {
	p := strings.TrimSpace(path)
	if p == "" {
		return "# Croft RSVP\n\nOn-chain event RSVPs with capacity caps and deposit-fair cancellation."
	}
	ownerStr := p
	pageID := ""
	if idx := strings.IndexByte(p, '/'); idx >= 0 {
		ownerStr = p[:idx]
		pageID = p[idx+1:]
	}
	owner := address(ownerStr)
	if !owner.IsValid() {
		return "# Invalid address\n\n`" + croftkit.SanitizeInline(p) + "` is not a valid Gno address."
	}
	return (adapter{}).Render(croftkit.RenderCtx{Owner: owner, PageID: pageID})
}

// Widget returns the croftkit.Widget adapter for registration in the host realm
// or in Mode B standalone realms.
func Widget() croftkit.Widget {
	return adapter{}
}

type adapter struct{}

func (adapter) Kind() string { return "rsvp" }

func (adapter) Describe() string {
	return "On-chain event RSVP with capacity cap, deposit-fair Cancel & check-ins"
}

func (adapter) ValidateCfg(cfg string) error {
	_, _, _, err := parseRsvpCfg(cfg)
	return err
}

func (adapter) Render(ctx croftkit.RenderCtx) string {
	pid := strings.TrimSpace(ctx.PageID)
	var sb strings.Builder
	sb.WriteString("### Event RSVP\n\n")

	ev := getEvent(ctx.Owner, pid)
	if ev == nil {
		cfgURL := txlink.Realm(realmPath).NewLink("ConfigureForOwner").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid, "capacity", "50").
			URL()
		sb.WriteString("> [!TIP]\n> **Owner tip:** Click **Configure RSVP** below, enter your event `title` and max `capacity` (e.g. `50`), then approve in Adena to open registration.\n\n")
		sb.WriteString("_Event not configured yet._ ")
		sb.WriteString(`<gno-button href="`)
		sb.WriteString(cfgURL)
		sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "🎟️") + `Configure RSVP" variant="` + croftkit.AccentButtonVariant(ctx.ButtonStyle, ctx.Accent) + `" />`)
		sb.WriteByte('\n')
		return sb.String()
	}

	count := ev.Attendees.Size()
	pct := 0
	if ev.Capacity > 0 {
		pct = (count * 100) / ev.Capacity
	}
	btnVariant := croftkit.AccentButtonVariant(ctx.ButtonStyle, ctx.Accent)

	sb.WriteString("<gno-columns>\n\n")
	sb.WriteString("<gno-frame>\n\n")
	sb.WriteString("**")
	sb.WriteString(croftkit.SanitizeInline(ev.Title))
	sb.WriteString("**\n\n")
	if ev.StartUnix > 0 {
		sb.WriteString(formatCountdown(ev.StartUnix))
		sb.WriteString("\n\n")
	}
	sb.WriteString("`")
	sb.WriteString(progressBar(pct))
	sb.WriteString("` **")
	sb.WriteString(strconv.Itoa(count))
	sb.WriteString(" / ")
	sb.WriteString(strconv.Itoa(ev.Capacity))
	sb.WriteString(" seats**")
	if ev.Closed {
		sb.WriteString(" _(closed)_")
	} else if count >= ev.Capacity {
		sb.WriteString(" _(full)_")
	}
	sb.WriteString("\n\n")

	if !ev.Closed && count < ev.Capacity {
		joinURL := txlink.Realm(realmPath).NewLink("Join").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid).
			URL()
		privURL := txlink.Realm(realmPath).NewLink("JoinPrivate").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid).
			URL()
		sb.WriteString(`<gno-button href="`)
		sb.WriteString(joinURL)
		sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "🎟️") + `RSVP" variant="`)
		sb.WriteString(btnVariant)
		sb.WriteString(`" /> `)
		sb.WriteString(`<gno-button href="`)
		sb.WriteString(privURL)
		sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "🕵️") + `Private RSVP" variant="outline" /> `)
	}
	cancelURL := txlink.Realm(realmPath).NewLink("Cancel").
		AddArgs("owner", ctx.Owner.String(), "pageID", pid).
		URL()
	sb.WriteString(`<gno-button href="`)
	sb.WriteString(cancelURL)
	sb.WriteString(`" label="Cancel RSVP" variant="outline" />`)
	sb.WriteString("\n\n</gno-frame>\n\n")

	sb.WriteString("<gno-columns-sep />\n\n")
	sb.WriteString("<gno-frame>\n\n")
	sb.WriteString("**Attendees (")
	sb.WriteString(strconv.Itoa(count))
	sb.WriteString(")**\n\n")
	if count == 0 {
		sb.WriteString("_No attendees yet — claim the first seat!_\n")
	} else {
		shown := 0
		anonCount := 0
		for i := len(ev.Order) - 1; i >= 0; i-- {
			raw := ev.Attendees.Get(ev.Order[i])
			if raw == nil {
				continue
			}
			a := raw.(*Attendee)
			if a.Anonymous {
				anonCount++
				continue
			}
			if shown >= MaxRenderList {
				continue
			}
			shown++
			attLabel := "`" + shortAddr(a.Addr.String()) + "`"
			if ctx.LookupProfile != nil {
				if dn, _ := ctx.LookupProfile(a.Addr); dn != "" {
					attLabel = "**" + croftkit.SanitizeInline(dn) + "**"
				}
			}
			sb.WriteString("- ")
			sb.WriteString(attLabel)
			if a.CheckedIn {
				if croftkit.ShowWidgetEmojis(ctx) {
					sb.WriteString(" ✅")
				} else {
					sb.WriteString(" (checked in)")
				}
			}
			if a.Note != "" {
				sb.WriteString(" — ")
				sb.WriteString(croftkit.SanitizeInline(a.Note))
			}
			sb.WriteByte('\n')
		}
		if anonCount > 0 {
			sb.WriteString("- _" + croftkit.EmojiPrefix(ctx, "🕵️") + "+")
			sb.WriteString(strconv.Itoa(anonCount))
			sb.WriteString(" private attendee(s)_\n")
		}
	}
	sb.WriteString("\n</gno-frame>\n\n")
	sb.WriteString("</gno-columns>\n")
	return sb.String()
}

func formatCountdown(startUnix int64) string {
	now := time.Now().Unix()
	dateStr := time.Unix(startUnix, 0).UTC().Format("Jan 2, 2006 · 15:04 UTC")
	diff := startUnix - now
	if diff <= 0 {
		return "🎉 **Event started** _(" + dateStr + ")_"
	}
	days := diff / 86400
	hours := (diff % 86400) / 3600
	mins := (diff % 3600) / 60
	return "⏳ **" + strconv.FormatInt(days, 10) + "d : " +
		strconv.FormatInt(hours, 10) + "h : " +
		strconv.FormatInt(mins, 10) + "m** remaining _(" + dateStr + ")_"
}

// --- Internal helpers ---

func requireUserCaller(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	return caller.Address()
}

func getEvent(owner address, pageID string) *Event {
	v := events.Get(croftkit.ScopeKey(owner, pageID))
	if v == nil {
		return nil
	}
	return v.(*Event)
}

func progressBar(pct int) string {
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}
	filled := pct / 10
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

func shortAddr(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
