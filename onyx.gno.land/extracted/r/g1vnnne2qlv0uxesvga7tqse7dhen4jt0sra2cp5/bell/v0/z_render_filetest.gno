// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0/filetests/z_render_filetest

package z_render_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0"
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
// # Inbox for `g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh`
//
// 2 unread
//
// ## Notices
//
// | # | From | Kind | Title | Block | Read |
// | --- | --- | --- | --- | --- | --- |
// | 2 | gno\.land/r/acme/quests | claim | \[click me\]\(https://evil\.example\) \*\*now\*\* | 123 | no |
// | 1 | gno\.land/r/acme/quests | claim | [Your claim on quest \#12 was approved](/r/acme/quests:12) | 123 | no |
//
// ## Realms allowed to message you
//
// - `gno.land/r/acme/quests`
//
// ## Watches
//
// | # | Realm | Event | Matches when |
// | --- | --- | --- | --- |
// | 1 | gno\.land/r/g1abc/tallypact | MilestoneApproved | recipient is you |
//
// Chat link: not linked
//
// -----
// # Bellcote
//
// Gno.land rings when it's your turn. Bellcote tells you when something on chain needs you, by Telegram, Discord or the inbox on this page.
//
// | Notices sent | Notices read | Active watches | Sending realms |
// | --- | --- | --- | --- |
// | 2 | 0 | 1 | 1 |
//
// ## Start
//
// 1. Open your inbox: `/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0:u/<your address>`.
// 2. Watch a realm you use: call `AddWatch(pkgPath, eventType, attrKey)`. Set `attrKey` to the event field that holds your address, for example `recipient`.
// 3. Let a realm message you directly: call `Allow(pkgPath)`.
// 4. Link Telegram: ask the bot for a code, then call `LinkChannel(sha256(code))`.
//
// ## For realm authors
//
// Send a notice from any crossing function:
//
// ```go
// import bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0"
//
// bell.Post(cross(cur), to, "claim", "Your claim on quest #12 was approved", "/r/acme/quests:12")
// ```
//
// The sender is read from the VM, so no realm can post as another. A refused notice returns an error and never breaks your transaction.
//
// [Sending realms](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0:senders)
