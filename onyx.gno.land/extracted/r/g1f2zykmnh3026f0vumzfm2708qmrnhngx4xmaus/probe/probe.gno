// Isolated local transaction probe; not a credential implementation.
package probe
import ("chain/runtime"; "strconv")
var count int
var lastCaller string
func Bump(cur realm) {
 if cur.Previous().PkgPath() != "" { panic("direct user required") }
 count++
 lastCaller=cur.Previous().Address().String()
}
func Fail(cur realm) {
 count=999
 lastCaller="must rollback"
 panic("intentional rollback probe")
}
func Observe(cur realm) string { return cur.Previous().PkgPath() }
func Snapshot() string { return strconv.Itoa(count)+"|"+lastCaller }
func Height() int64 { return runtime.ChainHeight() }
func Render(_ string) string { return Snapshot() }
