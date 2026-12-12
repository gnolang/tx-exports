// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3/filetests/z_render_filetest

package z_render_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3"
)

var (
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	quests = "gno.land/r/acme/quests"
	spam   = "gno.land/r/evil/spam"
)


func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Allow(cross(cur), quests)
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.AddWatch(cross(cur), "gno.land/r/g1abc/tallypact", "MilestoneApproved", "recipient")
	testing.SetRealm(testing.NewCodeRealm(quests))
	bell.Post(cross(cur), alice, "claim", "Your claim on quest #12 was approved", "/r/acme/quests:12")
	testing.SetRealm(testing.NewCodeRealm(quests))
	bell.Post(cross(cur), alice, "claim", "[click me](https://evil.example) **now**", "")

	println(bell.Render("u/" + alice.String()))
	println("-----")
	println(bell.Render(""))
}

// Output:
// # 📬 Inbox
//
// `g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh`
//
// **2 unread** · 1 watch · 1 realm allowed · chat not linked
//
// ## Notices
//
// | | Notice | From | Block | |
// | :---: | --- | --- | ---: | --- |
// | ● | **\[click me\]\(https://evil\.example\) \*\*now\*\*** · claim | [acme/quests](/r/acme/quests) | 123 | [Mark read](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Ack&id=2) · [Dismiss](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Dismiss&id=2) |
// | ● | **[Your claim on quest \#12 was approved](/r/acme/quests:12)** · claim | [acme/quests](/r/acme/quests) | 123 | [Mark read](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Ack&id=1) · [Dismiss](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Dismiss&id=1) |
//
// [Mark all read](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=AckAll) · [Clear read notices](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=ClearRead)
//
// Holds up to 50. Unread notices are never overwritten: when the inbox is full of unread ones, senders are turned away and told why. One realm can keep at most 20 unread here, so it can't crowd out the others.
//
// ## Watches
//
// | # | App | Event | Alerts you | |
// | ---: | --- | --- | --- | --- |
// | 1 | [g1abc/tallypact](/r/g1abc/tallypact) | `MilestoneApproved` | when `recipient` is you | [Remove](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=RemoveWatch&id=1) |
//
// [+ Add a watch](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=AddWatch)
//
// ## Realms allowed to message you
//
// | Realm | |
// | --- | --- |
// | [acme/quests](/r/acme/quests) | [Revoke](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Revoke&sender=gno.land/r/acme/quests) |
//
// [+ Allow a realm](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Allow)
//
// ---
//
// [Link a chat](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=LinkChannel) · [Unlink chats](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Unlink) · [← Bellcote](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3)
//
// -----
// # 🔔 Bellcote
//
// **Gno.land rings when it's your turn.**
//
// Bellcote tells you when something on chain needs you: a bounty claimed, an escrow milestone approved, a game challenge. Alerts arrive on Telegram or Discord within seconds, and wait for you in an inbox on this page.
//
// | Notices sent | Notices read | Active watches | Realms sending |
// | :---: | :---: | :---: | :---: |
// | **2** | **0** | **1** | **1** |
//
// ## Get started
//
// **1. Link a chat.** Send `/start` to the Bellcote bot on Telegram, or run `/bellcote link` on Discord. Sign the code it gives you; only its hash goes on chain.
//
// **2. Watch an app you already use.** [Add a watch](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=AddWatch) on any realm's event. Name the field that holds your address and you'll hear only about events that concern you. No change to the app is needed: watch `ChallengeCreated` on tengen with the field `opponent`, and you'll know the moment someone challenges you.
//
// **3. Let an app message you.** [Allow a realm](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3$help&func=Allow) to send you notices directly. Nothing reaches you until you do.
//
// Then open your inbox at `/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3:u/<your address>`.
//
// ## For realm authors
//
// Send a notice from any crossing function, in one line:
//
// ```go
// import bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3"
//
// bell.Post(cross(cur), to, "claim", "Your claim on quest #12 was approved", "/r/acme/quests:12")
// ```
//
// - **Unforgeable.** The sender is read from the VM, so no realm can post as another, and users can't post at all.
// - **Opt-in and rate-limited on chain.** No realm reaches someone who hasn't allowed it, and limits per realm and per recipient stop floods.
// - **Never breaks your transaction.** A refused notice returns an error instead of panicking.
//
// ---
//
// [Sending realms](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3:senders) · [Source and relay](https://github.com/phoenix-2203/bellcote)
