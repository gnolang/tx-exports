package idox_rooms_v2

import (
	"strings"

	rooms "gno.land/p/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/rooms_v2"
	"gno.land/r/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/idox_creds"
)

const (
	ModePublicBoard  = rooms.ModePublicBoard
	ModePrivateVault = rooms.ModePrivateVault
)

// SoulboundGate adapts idox_creds to the generic rooms.Gate interface.
type SoulboundGate struct{}

func (SoulboundGate) CanAccess(r *rooms.Room, caller address) bool {
	parts := strings.SplitN(r.GateRule, ":", 2)
	if len(parts) != 2 {
		return false
	}
	return idox_creds.HasActiveCredential(caller, parts[0], parts[1])
}

var hub = rooms.NewHub("Idox Soulbound Rooms", SoulboundGate{})

func RegisterEncryptionKey(cur realm, pubKey, credType, jurisdiction string) {
	caller := cur.Previous().Address()
	if !idox_creds.HasActiveCredential(caller, credType, jurisdiction) {
		panic("soulbound credential missing or revoked")
	}
	hub.RegisterEncryptionKey(caller, pubKey)
}

func CreateRoom(cur realm, roomID string, mode uint8, credType, jurisdiction, vaultID string) {
	hub.CreateRoom(cur.Previous().Address(), roomID, mode, credType+":"+jurisdiction, vaultID)
}

func PostPublic(cur realm, roomID, bodyOrCID string) {
	hub.PostPublic(cur.Previous().Address(), roomID, bodyOrCID)
}

func SetWrappedKey(cur realm, roomID string, member address, wrappedKey string) {
	hub.SetWrappedKey(cur.Previous().Address(), roomID, member, wrappedKey)
}

func SyncEncryptedHead(cur realm, roomID, headCID string) {
	hub.SyncEncryptedHead(cur.Previous().Address(), roomID, headCID)
}

func CanAccess(roomID string, user address) bool {
	return hub.CanAccess(roomID, user)
}

func Render(path string) string {
	return hub.Render(path)
}
