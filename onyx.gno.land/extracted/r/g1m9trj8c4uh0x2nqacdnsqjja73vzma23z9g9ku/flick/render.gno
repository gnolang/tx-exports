package flick

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the realm page on gnoweb: "" is the home page,
// "e/<id>" shows one Flick (envelope).
func Render(path string) string {
	if strings.HasPrefix(path, "e/") {
		id, err := strconv.ParseInt(path[2:], 10, 64)
		if err != nil || id <= 0 {
			return "# Flick\n\nThere is no such Flick.\n"
		}
		return renderEnvelope(id)
	}
	return renderHome()
}

func gnotStr(ugnot int64) string {
	whole := ugnot / gnot
	frac := ugnot % gnot
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+gnot, 10)[1:] // zero-padded to 6 digits
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Flick\n\n")
	b.WriteString("**The social payment layer for Gno.land.** ")
	b.WriteString("Send GNOT by private link, Discord mention or Telegram reply. Request payments with a link. Friends can set up a wallet before they claim.\n\n")
	if appURL != "" {
		base := strings.TrimSuffix(appURL, "/")
		b.WriteString("**Try it:** [Send GNOT by link](" + base + "/send) · [Request GNOT](" + base + "/request) · ")
		b.WriteString("[Add the bot to Discord or Telegram](" + appURL + ")\n\n")
	}
	if paused {
		b.WriteString("> New Flicks are paused. Claims, cancels and refunds still work.\n\n")
	}

	b.WriteString("## Live numbers\n\n")
	b.WriteString("- **" + gnotStr(statDelivered) + "** delivered in " + count(statDeliveries, "delivery", "deliveries") +
		" (link claims, chat sends and payment requests)\n")
	b.WriteString("- **" + itoa(int64(envelopes.size())) + "** " + noun(int64(envelopes.size()), "Flick", "Flicks") + " waiting right now\n")
	b.WriteString("- **" + itoa(statEnvelopes) + "** " + noun(statEnvelopes, "Flick that has", "Flicks that have") + " waited on-chain so far\n")
	b.WriteString("- **" + itoa(int64(bindings.size())) + "** " +
		noun(int64(bindings.size()), "chat account", "chat accounts") + " with a receiving address\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("- **Send by link.** Your browser makes a one-time key; its secret half lives only in the link. ")
	b.WriteString("The GNOT waits here until someone opens the link and picks an address. A relay submits the claim and earns a small fee, so the recipient pays nothing.\n")
	b.WriteString("- **Send in Discord or Telegram.** Mention someone on Discord or reply to a Telegram message. ")
	b.WriteString("GNOT waits until they link a wallet. New accounts may need to wait for daily limits to reset.\n")
	b.WriteString("- **Waiting Flicks can be cancelled.** The sender can cancel at any time before delivery or refund.\n")
	b.WriteString("- **Nobody else can redirect the funds.** The relay, the bot and the admin can only send GNOT to the chosen recipient or back to the sender. ")
	b.WriteString("The bot can set a receiving address only for a chat account that has none, never replace one, ")
	b.WriteString("and how much can reach a newly set receiving address each day is capped.\n\n")

	l := limits
	b.WriteString("## Limits\n\n")
	b.WriteString("- Amount per Flick: " + gnotStr(l.MinAmount) + " to " + gnotStr(l.MaxAmount) + "\n")
	b.WriteString("- Relay fee (paid by the sender, so the recipient pays no gas): from " + gnotStr(l.MinFee) + "\n")
	b.WriteString("- Unclaimed Flicks become eligible for a refund after " + durationText(l.DefaultExpiryHours) +
		" by default (up to " + durationText(l.MaxExpiryHours) + ")\n")
	b.WriteString("- Most that can wait for one chat account: " + gnotStr(l.MaxPendingPerHandle) + "\n")
	return b.String()
}

// platformName returns "Discord" or "Telegram" for a handle, else "".
func platformName(handle string) string {
	if strings.HasPrefix(handle, "discord:") {
		return "Discord"
	}
	if strings.HasPrefix(handle, "telegram:") {
		return "Telegram"
	}
	return ""
}

func renderEnvelope(id int64) string {
	title := "# Flick #" + itoa(id) + "\n\n"
	env := getEnvelope(id)
	if env == nil {
		if id > lastID {
			return title + "There is no Flick #" + itoa(id) + " yet.\n"
		}
		return title + "Flick #" + itoa(id) + " is no longer waiting: it was delivered, cancelled, or returned to the sender. " +
			"Every step stays in the chain’s transaction history.\n"
	}
	var b strings.Builder
	b.WriteString(title)
	b.WriteString("- **Amount:** " + gnotStr(env.Amount) + "\n")
	platform := ""
	if env.Kind == kindHandle {
		platform = platformName(env.Key)
		userID := env.Key[strings.Index(env.Key, ":")+1:]
		if platform != "" {
			b.WriteString("- **For:** a " + platform + " user (ID " + sanitize.InlineText(userID) + ")\n")
		} else {
			b.WriteString("- **For:** " + sanitize.InlineText(env.Key) + "\n")
		}
	} else {
		b.WriteString("- **For:** whoever holds the link\n")
	}
	b.WriteString("- **From:** " + env.Sender.String() + "\n")
	b.WriteString("- **Created:** " + dateText(env.Created) + "\n")
	b.WriteString("- **Expires:** " + dateText(env.Expires) + "\n")
	if env.Memo != "" {
		b.WriteString("- **Note:** " + sanitize.InlineText(env.Memo) + "\n")
	}
	b.WriteString("\n")
	switch {
	case now() >= env.Expires:
		b.WriteString("This Flick has expired but can still be claimed until it is cancelled or refunded. ")
		b.WriteString("Anyone can call `Refund` to return the amount to the sender and collect the relay fee.\n")
	case env.Kind != kindHandle:
		b.WriteString("Waiting to be claimed. Got the link? Open it to collect: the recipient needs no GNOT and pays no fees.\n")
	case platform != "":
		b.WriteString("Waiting for this " + platform + " user. If it’s you, use the Claim button under the bot’s message ")
		b.WriteString("or send /claim to the Flick bot.\n")
	default:
		b.WriteString("Waiting for this chat account to set a receiving address.\n")
	}
	return b.String()
}

func dateText(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}

// count returns "1 delivery" / "2 deliveries".
func count(n int64, one, many string) string {
	return itoa(n) + " " + noun(n, one, many)
}

func noun(n int64, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

// durationText shows whole days when hours divide evenly, else hours.
func durationText(hours int64) string {
	if hours%24 == 0 {
		return plural(hours/24, "day")
	}
	return plural(hours, "hour")
}

func plural(n int64, unit string) string {
	if n == 1 {
		return "1 " + unit
	}
	return itoa(n) + " " + unit + "s"
}
