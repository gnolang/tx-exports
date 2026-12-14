// Package door is a small realm that opens only for graduates of accredited schools.
// It knows no school by name: it trusts one accreditor and asks Certly the rest.
package door // realm mẫu dùng Certly làm khóa cửa [tự đặt]

import ( // thư viện dùng trong file
	"chain/runtime" // lấy số block hiện tại
	"strconv"       // đổi số sang chữ
	"strings"       // xử lý chuỗi

	"gno.land/p/nt/avl/v0"                                          // cây avl để lưu khách
	"gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3" // realm Certly
) // hết import

const ( // cửa tin ai, và cần bằng gì
	Accreditor = address("g1ym9xegtjww46693tus9mj8z33pyhnr8ynwaqyj")   // đơn vị kiểm định duy nhất mà cửa tin [tự đặt]
	Title      = "Gno Realm Development"                               // tên khóa cần có [tự đặt]
	base       = "/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/door/v1" // đường dẫn web của realm [tự đặt]
) // hết const

var guests avl.Tree // ví khách -> block vào lần gần nhất [tự đặt]

// IsOpen cho biết ví holder có vào được bằng chứng chỉ của trường school không. Chỉ đọc.
func IsOpen(holder, school address) bool { // [tự đặt]
	return certly.HasCertUnder(holder, school, Accreditor, Title) // hỏi Certly, đọc trạng thái hiện tại
} // hết IsOpen

// Enter ghi tên ví đang gọi vào sổ khách, nếu cửa mở cho ví đó.
func Enter(cur realm, school address) { // [tự đặt]
	caller := cur.Previous().Address() // ví đang gọi hàm [tự đặt]
	if !IsOpen(caller, school) {       // thiếu bằng, hoặc trường không được kiểm định
		panic("door is closed: you need a valid \"" + Title + "\" certificate from a school our accreditor stands behind") // từ chối giao dịch
	} // hết if
	guests.Set(caller.String(), runtime.ChainHeight()) // ghi sổ khách
} // hết Enter

// Render trả về trang markdown cho gnoweb. Đường dẫn check?holder=...&school=... cho biết cửa mở hay đóng.
func Render(path string) string { // tên và chữ ký do Gno quy định
	out := "# The Door\n\nOpens only for people who hold a valid **" + Title + "** certificate from an accredited school. This realm has no list of schools. It trusts one accreditor, `" + Accreditor.String() + "`, and asks [Certly](" + strings.Replace(base, "door/v1", "certly/v3", 1) + ") the rest, live.\n\n" // giới thiệu [tự đặt]
	if strings.HasPrefix(path, "check?") {                                                                                                                                                                                                                                                                             // vừa gửi form kiểm tra
		holder, school := value(path, "holder"), value(path, "school") // hai địa chỉ đã nhập [tự đặt]
		if !holder.IsValid() || !school.IsValid() {                    // địa chỉ sai
			out += "> [!WARNING]\n> Enter two valid wallet addresses, starting with g1.\n\n" // báo lỗi nhập
		} else if IsOpen(holder, school) { // mở
			out += "> [!SUCCESS]\n> **Open.** This wallet can enter.\n\n" // báo mở
		} else { // đóng
			out += "> [!CAUTION]\n> **Closed.** The certificate is missing or revoked, or the school's accreditation was withdrawn.\n\n" // báo đóng
		} // hết if
	} // hết if
	out += "## Is it open for me?\n\n<gno-form path=\"check\">\n<gno-input name=\"holder\" type=\"text\" placeholder=\"Your wallet g1...\" />\n<gno-input name=\"school\" type=\"text\" placeholder=\"School wallet g1...\" />\n</gno-form>\n\n" // form kiểm tra, không cần ví
	out += "## Enter\n\n<gno-form exec=\"Enter\">\n<gno-input name=\"school\" type=\"text\" placeholder=\"School wallet g1...\" />\n</gno-form>\n\n"                                                                                             // form vào cửa, cần ký
	return out + "Wallets that have entered: " + strconv.Itoa(guests.Size()) + ".\n"                                                                                                                                                             // số khách
} // hết Render

// value lấy một địa chỉ từ chuỗi "check?holder=...&school=...".
func value(path, key string) address { // [tự đặt]
	for _, kv := range strings.Split(strings.TrimPrefix(path, "check?"), "&") { // duyệt từng cặp [tự đặt: kv]
		if strings.HasPrefix(kv, key+"=") { // đúng khóa cần tìm
			return address(strings.TrimPrefix(kv, key+"=")) // trả giá trị
		} // hết if
	} // hết for
	return "" // không có
} // hết value
