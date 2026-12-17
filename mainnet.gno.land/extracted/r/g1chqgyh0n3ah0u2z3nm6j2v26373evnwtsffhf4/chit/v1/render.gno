package chit

import (
	"chain/runtime/unsafe"
	"crypto/bech32"
	"strconv"
	"strings"
	"time"
)

// ownerPageSize bounds how many channels one owner page lists.
const ownerPageSize = 50

// Render shows the realm summary, one channel ("channel/<id>") or the
// channels of one owner ("owner/<g1...>").
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "channel/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "channel/"), 10, 64)
		if err != nil {
			return "Invalid channel id."
		}
		v := channels.Get(idKey(id))
		if v == nil {
			return "Channel " + strconv.FormatUint(id, 10) + " does not exist or was reclaimed."
		}
		return renderChannel(v.(*Channel))
	case strings.HasPrefix(path, "owner/"):
		return renderOwner(address(strings.TrimPrefix(path, "owner/")))
	}
	return "Not found."
}

func renderHome() string {
	return "# Chit channels\n\n" +
		"Pay-per-call channels for AI agents. An owner locks ugnot for one provider, the agent " +
		"pays each call with a signed receipt, and the provider collects with one `Settle`.\n\n" +
		"- Channels not yet reclaimed: " + strconv.Itoa(channels.Size()) + "\n" +
		"- Channels ever opened: " + strconv.FormatUint(lastID, 10) + "\n\n" +
		"See your channels at `:owner/<your g1 address>`.\n"
}

func renderOwner(owner address) string {
	if !isCanonical(owner) {
		return "Invalid address."
	}
	var b strings.Builder
	b.WriteString("# Channels of " + string(owner) + "\n\n")
	n := 0
	start := string(owner) + "/"
	end := string(owner) + "0" // '0' is the byte after '/'
	byOwner.Iterate(start, end, func(_ string, v any) bool {
		if n == ownerPageSize {
			b.WriteString("\nOnly the first " + strconv.Itoa(ownerPageSize) + " are listed.\n")
			return true
		}
		b.WriteString(renderChannel(channels.Get(idKey(v.(uint64))).(*Channel)))
		b.WriteString("\n")
		n++
		return false
	})
	if n == 0 {
		b.WriteString("No channels.\n")
	}
	return b.String()
}

func renderChannel(ch *Channel) string {
	id := strconv.FormatUint(ch.ID, 10)
	var b strings.Builder
	b.WriteString("## Channel " + id + "\n\n")
	b.WriteString("- Owner: " + string(ch.Owner) + "\n")
	b.WriteString("- Receivers: " + formatSplits(ch.Splits) + "\n")
	b.WriteString("- Capacity: " + strconv.FormatInt(ch.Capacity, 10) + " ugnot\n")
	b.WriteString("- Spent: " + strconv.FormatInt(ch.Settled, 10) + " ugnot\n")
	b.WriteString("- Expires: " + unixUTC(ch.ExpiresAt) + "\n")
	now := time.Now().Unix()
	switch {
	case now >= ch.Deadline():
		b.WriteString("- Status: ended, owner can [reclaim](" + helpLink("Reclaim", id) + ")\n")
	case now >= ch.End():
		state := "expired"
		if ch.ClosedAt != 0 {
			state = "closed"
		}
		b.WriteString("- Status: " + state + ", provider can settle until " + unixUTC(ch.Deadline()) + "\n")
	default:
		b.WriteString("- Status: open, owner can [close](" + helpLink("Close", id) + ")\n")
	}
	return b.String()
}

func unixUTC(sec int64) string {
	return time.Unix(sec, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// helpLink points at the gno.land form that calls fn on channel id; the
// realm path is read only to build the link, never to authorize.
func helpLink(fn, id string) string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land") + "$help&func=" + fn + "&id=" + id
}

// isCanonical reports whether addr is written the one way the chain writes
// it, which is how owner keys are stored.
func isCanonical(addr address) bool {
	hrp, data, err := bech32.DecodeToBase256(string(addr))
	if err != nil {
		return false
	}
	again, err := bech32.EncodeFromBase256(hrp, data)
	return err == nil && again == string(addr) && address(again).IsValid()
}
