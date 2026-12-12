package probeinit

import "chain/runtime/unsafe"

var deployer address

func init() { deployer = unsafe.OriginCaller() }

func Render(_ string) string { return "probeinit deployer " + deployer.String() }
