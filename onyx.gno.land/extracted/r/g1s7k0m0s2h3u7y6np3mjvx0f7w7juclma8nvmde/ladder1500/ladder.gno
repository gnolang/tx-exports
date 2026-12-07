package ladder1500

// Same import set as the real realm, trivial body: this exists to tell whether
// an import is what the approver oracle refuses, or something else is.
// pad 0000
// pad 0001
// pad 0002
// pad 0003
// pad 0004
// pad 0005
// pad 0006
// pad 0007
// pad 0008
// pad 0009
// pad 0010
// pad 0011
// pad 0012
// pad 0013
// pad 0014
// pad 0015
// pad 0016
// pad 0017
// pad 0018
// pad 0019
// pad 0020
// pad 0021
// pad 0022
// pad 0023
// pad 0024
// pad 0025
// pad 0026
// pad 0027
// pad 0028
// pad 0029
// pad 0030
// pad 0031
// pad 0032
// pad 0033
// pad 0034
// pad 0035
// pad 0036
// pad 0037
// pad 0038
// pad 0039
// pad 0040
// pad 0041
// pad 0042
// pad 0043
// pad 0044
// pad 0045
// pad 0046
// pad 0047
// pad 0048
// pad 0049
// pad 0050
// pad 0051
// pad 0052
// pad 0053
// pad 0054
// pad 0055
// pad 0056
// pad 0057
// pad 0058
// pad 0059
// pad 0060
// pad 0061
// pad 0062
// pad 0063
// pad 0064
// pad 0065
// pad 0066
// pad 0067
// pad 0068
// pad 0069
// pad 0070
// pad 0071
// pad 0072
// pad 0073
// pad 0074
// pad 0075
// pad 0076
// pad 0077
// pad 0078
// pad 0079
// pad 0080
// pad 0081
// pad 0082
// pad 0083
// pad 0084
// pad 0085
// pad 0086
// pad 0087
// pad 0088

import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"strings"
)

func Sum(s string) string {
	b := sha256.Sum256([]byte(strings.TrimSpace(s)))
	return strconv.Itoa(len(b))
}

func Height() int64 { return runtime.ChainHeight() }
