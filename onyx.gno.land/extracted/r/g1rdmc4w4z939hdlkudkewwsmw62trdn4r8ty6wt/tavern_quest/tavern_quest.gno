package tavern_quest

import (
"chain"
"chain/banker"
"chain/runtime"

"gno.land/p/g1rdmc4w4z939hdlkudkewwsmw62trdn4r8ty6wt/tavern_engine/v0"
)

var engine *tavern_engine.Engine

func init() {
engine = tavern_engine.NewEngine()
}

func PostQuest(cur realm, title string) uint64 {
reward := banker.OriginSend().AmountOf("ugnot")
return engine.PostQuest(runtime.OriginCaller(), title, reward, false)
}

func PostSybilQuest(cur realm, title string) uint64 {
reward := banker.OriginSend().AmountOf("ugnot")
return engine.PostQuest(runtime.OriginCaller(), title, reward, true)
}

func ClaimQuest(cur realm, id uint64) {
engine.ClaimOpen(runtime.OriginCaller(), id)
}

func ClaimSybilQuest(cur realm, id uint64, nullifier string, expiresAtHeight int64, signatureHex string) {
engine.ClaimSybil(runtime.OriginCaller(), id, nullifier, runtime.ChainHeight(), expiresAtHeight, signatureHex)
}

func SubmitAndPayout(cur realm, id uint64, deliverable string) {
q := engine.CompleteQuest(runtime.OriginCaller(), id, deliverable)
pkgAddr := runtime.CurrentRealm().Address()
bnk := banker.NewBanker(banker.BankerTypeRealmSend)
bnk.SendCoins(pkgAddr, q.Hunter, chain.Coins{chain.NewCoin("ugnot", q.RewardUgnot)})
}

func Render(path string) string {
return engine.Render()
}