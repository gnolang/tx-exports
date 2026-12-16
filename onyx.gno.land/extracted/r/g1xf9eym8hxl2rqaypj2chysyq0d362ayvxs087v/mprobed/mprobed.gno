// Package mprobed is a throwaway probe: coins and a draw from the block time.
package mprobed

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/sha256"
	"encoding/binary"
	"strconv"
	"time"
)

var last uint64

func Draw(cur realm, to address) {
	h := sha256.Sum256([]byte(strconv.FormatInt(time.Now().UnixNano(), 10) + "|" + strconv.FormatInt(runtime.ChainHeight(), 10)))
	last = binary.BigEndian.Uint64(h[:8])
	chain.Emit("Drawn", "n", strconv.FormatUint(last, 10))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", int64(last%3))})
}

func Render(path string) string { return "probe d" }
