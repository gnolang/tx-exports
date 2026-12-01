package probe2

import (
	"strconv"

	"gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/ring/v0"
)

func Render(_ string) string { return "members: " + strconv.Itoa(ring.Size()) }
