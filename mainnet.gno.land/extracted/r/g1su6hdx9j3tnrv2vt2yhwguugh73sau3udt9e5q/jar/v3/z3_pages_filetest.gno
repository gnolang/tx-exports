// What users see on gnoweb at each step of a move, on the old page and the
// new one.

// PKGPATH: gno.land/r/test/pages
package pages

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	jarv0 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	jarv1 "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3"
)

const (
	v0path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0"
	v1path = "gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3"
)

var (
	admin = address("g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

type saving struct {
	who    address
	amount int64
	note   string
}

func main(cur realm) {
	for _, s := range []saving{
		{alice, 5_000_000, "rent for march"},
		{bob, 2_500_000, "bike: new chain"},
	} {
		coins := chain.Coins{{"ugnot", s.amount}}
		testing.SetRealm(testing.NewUserRealm(s.who))
		testing.SetOriginSend(coins)
		testing.IssueCoins(chain.PackageAddress(v0path), coins)
		jarv0.Deposit(cross(cur), s.note)
	}
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(admin))
	jarv0.Announce(cross(cur), v1path, "adds savings goals")
	page("v0 before v1 checks in", jarv0.Render(""))
	page("v1 before it checks in", jarv1.Render(""))

	jarv1.Ready(cross(cur))
	testing.SkipHeights(5)
	page("v0 during the notice", jarv0.Render(""))
	page("v1 during the notice", jarv1.Render(""))

	testing.SkipHeights(25)
	page("v0 after the notice", jarv0.Render(""))
	page("v1 after the notice", jarv1.Render(""))

	testing.SetRealm(testing.NewUserRealm(bob))
	jarv1.Pull(cross(cur), 1)
	page("v0 while frozen", jarv0.Render(""))
	page("v1 while importing", jarv1.Render(""))
	println("========== v0 as JSON while frozen")
	println(jarv0.Move())

	jarv1.Pull(cross(cur), 100)
	page("v1 with every jar copied", jarv1.Render(""))
	jarv1.Finish(cross(cur))
	page("v0 after the move", jarv0.Render(""))
	page("v1 after the move", jarv1.Render(""))
	println("========== v1 as JSON after the move")
	println(jarv1.Move())
}

func page(title, md string) {
	println("========== " + title)
	println(md)
}

// Output:
// ========== v0 before v1 checks in
// # Jar
//
// Put GNOT in a jar with a note and take it out whenever you like.
//
// > [!WARNING]
// > **This realm is moving to [gno.land/r/g1su6h…9e5q/jar/v3](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3).**
// >
// > What changes: adds savings goals
// >
// > The new version has not checked in yet. The notice period of 30 blocks starts when it does. Until it does, everything works as usual, so you can leave if you disagree. Read the new code first: [gno.land/r/g1su6h…9e5q/jar/v3$source](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3$source).
//
// ## Jars
//
// | Owner | Saved | Note |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | rent for march |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | bike: new chain |
//
// 2 jars hold 7.5 GNOT.
//
// ## Use it
//
// Deposit sends GNOT with the call, so use your wallet or gnokey:
//
// ```
// gnokey maketx call \
//   -pkgpath gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0 \
//   -func Deposit -args "my note" -send 1000000ugnot \
//   -gas-fee 100000ugnot -gas-wanted 20000000 -broadcast \
//   -chainid dev -remote 127.0.0.1:26657 \
//   YOURKEY
// ```
//
// <gno-form exec="Withdraw">
//   <gno-input name="amount" type="number" placeholder="ugnot" description="Take ugnot out of your jar (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="SetNote">
//   <gno-input name="note" placeholder="What are you saving for?" />
// </gno-form>
//
//
// ========== v1 before it checks in
// # Jar v3
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!NOTE]
// > **Not open yet.** This version takes over the jars and coins of [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) once the move from it is done. Until then it accepts no changes.
//
// ## Move in
//
// v0 has announced this version. Check it in to start the notice period:
//
// <gno-form exec="Ready">
// </gno-form>
//
// ## Jars
//
// No jars yet.
//
//
// ========== v0 during the notice
// # Jar
//
// Put GNOT in a jar with a note and take it out whenever you like.
//
// > [!WARNING]
// > **This realm is moving to [gno.land/r/g1su6h…9e5q/jar/v3](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3).**
// >
// > What changes: adds savings goals
// >
// > The copy can start at block 153, in 25 blocks. Until it does, everything works as usual, so you can leave if you disagree. Read the new code first: [gno.land/r/g1su6h…9e5q/jar/v3$source](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3$source).
//
// ## Jars
//
// | Owner | Saved | Note |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | rent for march |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | bike: new chain |
//
// 2 jars hold 7.5 GNOT.
//
// ## Use it
//
// Deposit sends GNOT with the call, so use your wallet or gnokey:
//
// ```
// gnokey maketx call \
//   -pkgpath gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0 \
//   -func Deposit -args "my note" -send 1000000ugnot \
//   -gas-fee 100000ugnot -gas-wanted 20000000 -broadcast \
//   -chainid  -remote 127.0.0.1:26657 \
//   YOURKEY
// ```
//
// <gno-form exec="Withdraw">
//   <gno-input name="amount" type="number" placeholder="ugnot" description="Take ugnot out of your jar (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="SetNote">
//   <gno-input name="note" placeholder="What are you saving for?" />
// </gno-form>
//
//
// ========== v1 during the notice
// # Jar v3
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!NOTE]
// > **Not open yet.** This version takes over the jars and coins of [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) once the move from it is done. Until then it accepts no changes.
//
// ## Move in
//
// Checked in. The notice period ends at block 153, in 25 blocks. Then anyone can copy the jars.
//
// ## Jars
//
// No jars yet.
//
//
// ========== v0 after the notice
// # Jar
//
// Put GNOT in a jar with a note and take it out whenever you like.
//
// > [!WARNING]
// > **This realm is moving to [gno.land/r/g1su6h…9e5q/jar/v3](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3).**
// >
// > What changes: adds savings goals
// >
// > The notice period is over, so anyone can start the copy from [gno.land/r/g1su6h…9e5q/jar/v3](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3). Until it does, everything works as usual, so you can leave if you disagree. Read the new code first: [gno.land/r/g1su6h…9e5q/jar/v3$source](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3$source).
//
// ## Jars
//
// | Owner | Saved | Note |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | rent for march |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | bike: new chain |
//
// 2 jars hold 7.5 GNOT.
//
// ## Use it
//
// Deposit sends GNOT with the call, so use your wallet or gnokey:
//
// ```
// gnokey maketx call \
//   -pkgpath gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0 \
//   -func Deposit -args "my note" -send 1000000ugnot \
//   -gas-fee 100000ugnot -gas-wanted 20000000 -broadcast \
//   -chainid  -remote 127.0.0.1:26657 \
//   YOURKEY
// ```
//
// <gno-form exec="Withdraw">
//   <gno-input name="amount" type="number" placeholder="ugnot" description="Take ugnot out of your jar (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="SetNote">
//   <gno-input name="note" placeholder="What are you saving for?" />
// </gno-form>
//
//
// ========== v1 after the notice
// # Jar v3
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!NOTE]
// > **Not open yet.** This version takes over the jars and coins of [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) once the move from it is done. Until then it accepts no changes.
//
// ## Move in
//
// The notice period is over. Copy the jars, up to 100 per call:
//
// <gno-form exec="Pull">
//   <gno-input name="max" type="number" value="50" description="Jars per call" />
// </gno-form>
//
// ## Jars
//
// No jars yet.
//
//
// ========== v0 while frozen
// # Jar
//
// Put GNOT in a jar with a note and take it out whenever you like.
//
// > [!CAUTION]
// > **Moving to [gno.land/r/g1su6h…9e5q/jar/v3](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3): 1 of 2 jars copied.**
// > Changes are paused while the copy runs. Your coins stay here until the new version passes its checks. If it has not by block 273, anyone can call `Thaw` to reopen this realm.
//
// ## Jars
//
// | Owner | Saved | Note |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | rent for march |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | bike: new chain |
//
// 2 jars hold 7.5 GNOT.
//
//
// ========== v1 while importing
// # Jar v3
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!NOTE]
// > **Moving in from [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0): 1 jar stored so far.** It opens when `Finish` checks the copy against the old version.
//
// ## Move in
//
// 1 of 2 jars copied. Copy the rest, up to 100 per call:
//
// <gno-form exec="Pull">
//   <gno-input name="max" type="number" value="50" description="Jars per call" />
// </gno-form>
//
// ## Jars
//
// | Owner | Saved | Goal | Note |
// | --- | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | no goal | rent for march |
//
//
// ========== v0 as JSON while frozen
// {"out":{"state":"frozen","home":"gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0","successor":"gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3","note":"adds savings goals","notice":30,"deadline":120,"announcedAt":123,"checkedInAt":123,"exportFrom":153,"frozenAt":153,"thawFrom":274,"movedAt":0,"cursor":1,"total":2,"digest":"719103eef1025b9671ab4dc0cbe8ad8822e2a535a6f7877d77ac6d4a9a771cc9","coins":0,"burned":[]}}
// ========== v1 with every jar copied
// # Jar v3
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!NOTE]
// > **Moving in from [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0): 2 jars stored so far.** It opens when `Finish` checks the copy against the old version.
//
// ## Move in
//
// All jars are copied. `Finish` checks the copy against v0 and opens this version:
//
// <gno-form exec="Finish">
// </gno-form>
//
// ## Jars
//
// | Owner | Saved | Goal | Note |
// | --- | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | no goal | rent for march |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | no goal | bike: new chain |
//
//
// ========== v0 after the move
// # Jar
//
// Put GNOT in a jar with a note and take it out whenever you like.
//
// > [!NOTE]
// > **This realm moved to [gno.land/r/g1su6h…9e5q/jar/v3](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3) at block 153. Use [gno.land/r/g1su6h…9e5q/jar/v3](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3) from now on.**
// > 2 jars and 7.5 GNOT moved. The new version checked them against this one before it opened (digest `d13d27…f75d`). This page is read-only.
//
// ## Jars when they moved
//
// | Owner | Saved | Note |
// | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | rent for march |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | bike: new chain |
//
//
// ========== v1 after the move
// # Jar v3
//
// Put GNOT in a jar with a note, set a goal, and take it out whenever you like.
//
// > [!TIP]
// > **Moved from [gno.land/r/g1su6h…9e5q/jar/v0](/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0) at block 153.** 2 jars and 7.5 GNOT came over. The count, the digest `d13d27…f75d` and the coins matched the old version, so this version opened.
//
// ## Jars
//
// | Owner | Saved | Goal | Note |
// | --- | --- | --- | --- |
// | g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh | 5 GNOT | no goal | rent for march |
// | g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu | 2.5 GNOT | no goal | bike: new chain |
//
// 2 jars hold 7.5 GNOT.
//
// ## Use it
//
// Deposit sends GNOT with the call, so use your wallet or gnokey:
//
// ```
// gnokey maketx call \
//   -pkgpath gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3 \
//   -func Deposit -args "my note" -send 1000000ugnot \
//   -gas-fee 100000ugnot -gas-wanted 20000000 -broadcast \
//   -chainid  -remote 127.0.0.1:26657 \
//   YOURKEY
// ```
//
// <gno-form exec="SetGoal">
//   <gno-input name="goal" type="number" placeholder="ugnot" description="What you are saving towards, in ugnot (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="Withdraw">
//   <gno-input name="amount" type="number" placeholder="ugnot" description="Take ugnot out of your jar (1 GNOT = 1000000 ugnot)" />
// </gno-form>
//
// <gno-form exec="SetNote">
//   <gno-input name="note" placeholder="What are you saving for?" />
// </gno-form>
//
//
// ========== v1 as JSON after the move
// {"in":{"state":"open","home":"gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3","predecessor":"gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v0","count":2,"digest":"d13d274f75baed3a5c4f501f798588258c660bc06d43655f13fe9b312873f75d","coins":7500000,"openedAt":153},"out":{"state":"live","home":"gno.land/r/g1su6hdx9j3tnrv2vt2yhwguugh73sau3udt9e5q/jar/v3","successor":"","note":"","notice":30,"deadline":2400,"announcedAt":0,"checkedInAt":0,"exportFrom":0,"frozenAt":0,"thawFrom":0,"movedAt":0,"cursor":0,"total":0,"digest":"","coins":0,"burned":[]}}
