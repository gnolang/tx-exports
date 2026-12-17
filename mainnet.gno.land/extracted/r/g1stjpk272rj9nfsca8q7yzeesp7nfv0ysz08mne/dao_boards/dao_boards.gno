package dao_boards

import (
	"strings"

	"gno.land/p/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/rooms"
	"gno.land/p/nt/ufmt/v0"
)

var hub *rooms.Hub

func init(cur realm) {
	hub = rooms.NewHub("iDOX DAO Boards & Messaging", rooms.OpenGate{})
}

func CreateRoom(cur realm, roomID string, mode uint8, gateRule, contextRef string) {
	hub.CreateRoom(cur.Previous().Address(), roomID, mode, gateRule, contextRef)
}

func PostPublic(cur realm, roomID, bodyOrCID string) {
	hub.PostPublic(cur.Previous().Address(), roomID, bodyOrCID)
}

func RegisterEncryptionKey(cur realm, pubKey string) {
	hub.RegisterEncryptionKey(cur.Previous().Address(), pubKey)
}

func SetWrappedKey(cur realm, roomID string, member address, wrappedKey string) {
	hub.SetWrappedKey(cur.Previous().Address(), roomID, member, wrappedKey)
}

func SyncEncryptedHead(cur realm, roomID, headCID string) {
	hub.SyncEncryptedHead(cur.Previous().Address(), roomID, headCID)
}

func Render(path string) string {
	if path == "json/rooms" {
		var sb strings.Builder
		sb.WriteString("[")
		first := true
		hub.Rooms.Iterate("", "", func(key string, value any) bool {
			r := value.(*rooms.Room)
			if !first {
				sb.WriteString(",")
			}
			first = false
			sb.WriteString(ufmt.Sprintf(
				`{"id":%q,"mode":%d,"gate_rule":%q,"context_ref":%q,"archived":%v,"total_posts":%d}`,
				r.ID, uint8(r.Mode), r.GateRule, r.ContextRef, r.Archived, len(r.Posts),
			))
			return false
		})
		sb.WriteString("]")
		return sb.String()
	}
	return hub.Render(path)
}
