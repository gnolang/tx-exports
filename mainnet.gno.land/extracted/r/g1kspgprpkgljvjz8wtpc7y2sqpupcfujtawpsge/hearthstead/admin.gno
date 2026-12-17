package hearthstead

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// The admin keeps the village running, with a deliberately short list of
// powers: post an announcement, pause play while a problem is fixed, rename an
// offensive villager, mute someone in chat, and move the GNOT that players paid
// for land and HEARTH out of the vault. The admin cannot take or give anyone's
// gold, items, land or reputation. Every admin action is logged on the :admin
// page, and the admin can hand the role on or give it up for good.

const (
	maxAnnounce  = 160
	maxAdminLog  = 30
	MaxMuteHours = 7 * 24
)

type AdminEntry struct {
	At   time.Time
	Text string
}

var (
	admin     address // the deployer, until transferred or renounced
	announce  string
	paused    bool
	adminLog  []AdminEntry
	mutedTill = map[address]time.Time{}
	vaultOut  int64 // ugnot moved out of the vault so far
)

func init() {
	admin = unsafe.OriginCaller()
}

// Admin returns the current admin address ("" once renounced).
func Admin() address { return admin }

func adminOnly() {
	if admin == "" || realCaller() != admin {
		panic("only the Hearthstead admin can do that")
	}
}

func adminDid(text string) {
	adminLog = append(adminLog, AdminEntry{At: time.Now(), Text: text})
	if len(adminLog) > maxAdminLog {
		adminLog = adminLog[len(adminLog)-maxAdminLog:]
	}
	logEvent("🛡️ " + text)
}

// notPaused stops player actions while the admin has paused the village.
func notPaused() {
	if paused {
		panic("the village is paused by its admin; try again soon")
	}
}

// Announce shows a message at the top of the realm and the game client.
// An empty text removes it.
func Announce(cur realm, text string) {
	adminOnly()
	text = strings.TrimSpace(text)
	if text != "" {
		clean, ok := sanitizeMsg(text, maxAnnounce)
		if !ok {
			panic("announcement must be 1-160 plain ASCII characters without < > \" \\ ` [ ] |")
		}
		text = clean
	}
	announce = text
	if text == "" {
		adminDid("Announcement removed")
	} else {
		adminDid("Announcement: " + text)
	}
	chain.Emit("Announce", "text", text)
}

// SetPaused pauses or resumes every player action (reading still works).
func SetPaused(cur realm, pause bool) {
	adminOnly()
	if paused == pause {
		return
	}
	paused = pause
	if pause {
		adminDid("Village paused")
	} else {
		adminDid("Village resumed")
	}
	chain.Emit("SetPaused", "paused", strconv.FormatBool(pause))
}

// RenameVillager gives a villager a new name, for names that break the rules.
func RenameVillager(cur realm, name, newName string) {
	adminOnly()
	a, ok := lookupVillager(name)
	if !ok {
		panic("no villager called " + name)
	}
	if !validName(newName) {
		panic("name must be 3-16 letters, digits, _ or -")
	}
	if other, taken := byName[lowerStr(newName)]; taken && other != a {
		panic("that name is taken")
	}
	v := villagers[a]
	old := v.Name
	delete(byName, lowerStr(old))
	v.Name = newName
	byName[lowerStr(newName)] = a
	adminDid("Renamed " + old + " to " + newName)
	chain.Emit("RenameVillager", "villager", a.String(), "from", old, "to", newName)
}

// Mute stops a villager from chatting for `hours` hours (0 lifts it) and
// removes their messages from the town square.
func Mute(cur realm, name string, hours int) {
	adminOnly()
	a, ok := lookupVillager(name)
	if !ok {
		panic("no villager called " + name)
	}
	if hours < 0 || hours > MaxMuteHours {
		panic("hours must be between 0 and " + strconv.Itoa(MaxMuteHours))
	}
	v := villagers[a]
	if hours == 0 {
		delete(mutedTill, a)
		adminDid("Unmuted " + v.Name)
		chain.Emit("Mute", "villager", a.String(), "hours", "0")
		return
	}
	mutedTill[a] = time.Now().Add(time.Duration(hours) * time.Hour)
	kept := townChat[:0]
	for _, m := range townChat {
		if m.From != a {
			kept = append(kept, m)
		}
	}
	townChat = kept
	v.LastSaid = ""
	adminDid("Muted " + v.Name + " for " + strconv.Itoa(hours) + "h")
	chain.Emit("Mute", "villager", a.String(), "hours", strconv.Itoa(hours))
}

func mustNotBeMuted(v *Villager, now time.Time) {
	if until, ok := mutedTill[v.Addr]; ok && now.Before(until) {
		panic("you are muted for " + dur(until.Sub(now)))
	}
}

// WithdrawVault sends `ugnot` of the GNOT that players paid for land and HEARTH
// from the realm to `to`, for example a treasury wallet that pays out rewards
// later. Players' in-game gold, items and land are not touched.
func WithdrawVault(cur realm, to address, ugnot int64) {
	adminOnly()
	if !to.IsValid() {
		panic("invalid address")
	}
	if ugnot <= 0 {
		panic("amount must be more than 0 ugnot")
	}
	self := cur.Address()
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if have := bk.GetCoins(self).AmountOf("ugnot"); ugnot > have {
		panic("the vault only holds " + i64(have) + " ugnot")
	}
	bk.SendCoins(self, to, chain.NewCoins(chain.NewCoin("ugnot", ugnot)))
	vaultOut += ugnot
	adminDid("Sent " + gnotText(ugnot) + " GNOT from the vault to " + to.String())
	chain.Emit("WithdrawVault", "to", to.String(), "ugnot", i64(ugnot))
}

// VaultOut is how much GNOT (in ugnot) has left the vault through WithdrawVault.
func VaultOut() int64 { return vaultOut }

// gnotText writes ugnot as GNOT, e.g. 1500000 -> "1.5".
func gnotText(ugnot int64) string {
	whole, frac := ugnot/1000000, ugnot%1000000
	if frac == 0 {
		return i64(whole)
	}
	f := strings.TrimRight(strconv.FormatInt(frac+1000000, 10)[1:], "0")
	return i64(whole) + "." + f
}

// TransferAdmin hands the admin role to another address.
func TransferAdmin(cur realm, to address) {
	adminOnly()
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
	adminDid("Admin handed to " + to.String())
	chain.Emit("TransferAdmin", "to", to.String())
}

// RenounceAdmin removes the admin role for good: nobody can use these powers again.
func RenounceAdmin(cur realm) {
	adminOnly()
	admin = ""
	paused = false
	adminDid("Admin role renounced; the village now runs on its own")
	chain.Emit("RenounceAdmin")
}

func renderAdmin() string {
	var sb strings.Builder
	sb.WriteString("# 🛡️ Admin & moderation\n\n" + navBar())
	sb.WriteString("The admin can only post announcements, pause play while a problem is fixed, rename a villager whose name breaks the rules, mute someone in chat, and move the GNOT players paid for land and HEARTH out of the vault. They cannot touch anyone's gold, items, land or reputation, and every action is listed below.\n\n")
	who := "*nobody: the role was renounced*"
	if admin != "" {
		who = "`" + admin.String() + "`"
		if v, ok := villagers[admin]; ok {
			who += " (" + villagerLink(v.Addr) + ")"
		}
	}
	state := "▶️ running"
	if paused {
		state = "⏸️ paused"
	}
	sb.WriteString("**Admin:** " + who + " · **Village:** " + state + "\n\n")
	sb.WriteString("**GNOT vault:** " + gnotText(ugnotIn) + " GNOT paid in · " + gnotText(vaultOut) + " GNOT sent out\n\n")
	if announce != "" {
		sb.WriteString("> 📣 " + announce + "\n\n")
	}
	if admin != "" {
		sb.WriteString("**Admin actions:** [Announce](" + action("Announce") + ") · [Pause](" + action("SetPaused", "pause", "true") + ") · [Resume](" + action("SetPaused", "pause", "false") + ") · [Rename a villager](" + action("RenameVillager") + ") · [Mute](" + action("Mute") + ") · [Withdraw GNOT](" + action("WithdrawVault") + ") · [Transfer](" + action("TransferAdmin") + ") · [Renounce](" + action("RenounceAdmin") + ")\n\n")
	}
	sb.WriteString("### Log\n\n")
	if len(adminLog) == 0 {
		sb.WriteString("Nothing yet.\n")
	}
	for i := len(adminLog) - 1; i >= 0; i-- {
		e := adminLog[i]
		sb.WriteString("- " + e.At.UTC().Format("Jan 2 15:04") + " · " + e.Text + "\n")
	}
	return sb.String()
}
