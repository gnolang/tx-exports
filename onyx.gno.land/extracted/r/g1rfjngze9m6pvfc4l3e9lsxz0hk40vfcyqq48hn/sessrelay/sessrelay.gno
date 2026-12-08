// Package sessrelay: calls sessprobe from a realm, to see session info one hop down.
package sessrelay

import probe "gno.land/r/g1rfjngze9m6pvfc4l3e9lsxz0hk40vfcyqq48hn/sessprobe"

func Relay(cur realm) string {
	return probe.FromRealm(cross(cur))
}
