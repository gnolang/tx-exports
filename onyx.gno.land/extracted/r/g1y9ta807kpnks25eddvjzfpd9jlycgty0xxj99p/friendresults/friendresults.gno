package friendresults

import (
    "chain/runtime/unsafe"
    "strconv"
)

// The deploying account owns the realm and may rotate its game publisher.
var owner address
var publisher address

type result struct {
    winner string
    replayHash string
}

var results = map[string]result{}

func init() {
    owner = unsafe.PreviousRealm().Address()
    publisher = owner
}

func validID(id string) bool {
    if len(id) != 36 { return false }
    for i := 0; i < len(id); i++ {
        c := id[i]
        if i == 8 || i == 13 || i == 18 || i == 23 {
            if c != '-' { return false }
        } else if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {
            return false
        }
    }
    return true
}

func validHash(hash string) bool {
    if len(hash) != 64 { return false }
    for i := 0; i < len(hash); i++ {
        c := hash[i]
        if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') { return false }
    }
    return true
}

// SetPublisher lets the owner authorize or rotate a separate game signing account.
func SetPublisher(cur realm, next address) {
    setPublisher(cur.Previous().Address(), next)
}

func setPublisher(caller, next address) {
    if caller != owner { panic("owner only") }
    if next == address("") { panic("invalid publisher") }
    publisher = next
}

// Publish records the game operator's result and the SHA-256 hash of its replay.
// The publisher is trusted to report the race accurately.
func Publish(cur realm, id, winner, replayHash string) {
    record(cur.Previous().Address(), id, winner, replayHash)
}

func record(caller address, id, winner, replayHash string) {
    if caller != publisher { panic("publisher only") }
    if !validID(id) || !validHash(replayHash) { panic("invalid race or replay hash") }
    if winner != "Brown" && winner != "White" && winner != "Tie" { panic("invalid winner") }
    if _, exists := results[id]; exists { panic("race already published") }
    results[id] = result{winner: winner, replayHash: replayHash}
}

func Render(path string) string {
    if len(path)>0 && path[0]=='/' { path=path[1:] }
    if path == "" { return "# Shaft Race\n\nFriend-race records: "+strconv.Itoa(len(results)) }
    if !validID(path) { return "Race result unavailable." }
    entry, exists := results[path]
    if !exists { return "Race result unavailable." }
    return "# Shaft Race\n\nRace: "+path+"\n\nWinner: "+entry.winner+"\n\nReplay SHA-256: "+entry.replayHash+"\n\nPublished by the game operator."
}
