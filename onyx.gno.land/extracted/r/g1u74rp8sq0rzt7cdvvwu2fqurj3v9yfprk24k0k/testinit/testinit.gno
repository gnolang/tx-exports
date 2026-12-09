package testinit

import (
	"chain"
	"chain/runtime/unsafe"
)

var (
	deployer address
	counter  int64
	items    map[int64]string
)

func init(cur realm) {
	deployer = unsafe.OriginCaller()
	counter = 42
	items = make(map[int64]string)
}

func GetCounter() int64 {
	return counter
}

func GetDeployer() address {
	return deployer
}

func Render(path string) string {
	return "testinit realm"
}
