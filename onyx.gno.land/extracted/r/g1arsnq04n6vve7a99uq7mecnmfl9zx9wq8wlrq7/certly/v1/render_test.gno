package certly // test giao diện nằm cùng package với realm

import ( // thư viện dùng trong test
	"strconv" // đổi số sang chữ
	"strings" // xử lý chuỗi
	"testing" // thư viện test chuẩn

	"gno.land/p/nt/uassert/v0" // hàm kiểm tra tiện lợi
) // hết import

func TestRenderEmptyAndErrors(cur realm, t *testing.T) { // trang rỗng và trang lỗi [tự đặt]
	uassert.True(t, strings.Contains(Render("cert/abc"), "That is not a certificate ID"))    // nhập chữ thay số
	uassert.True(t, strings.Contains(Render("cert/999999"), "No certificate has ID 999999")) // mã số không tồn tại
	uassert.True(t, strings.Contains(Render("check"), "That is not a certificate ID"))       // form gửi rỗng
	uassert.True(t, strings.Contains(Render("issuer/g1nobody"), "No issuer is registered"))  // người cấp không tồn tại
	uassert.True(t, strings.Contains(Render("nope"), "Page not found"))                      // đường dẫn lạ
	uassert.True(t, strings.Contains(Render("guide"), "exec=\"RegisterIssuer\""))            // trang hướng dẫn có form đăng ký
} // hết test

func TestRenderCertAndInjection(cur realm, t *testing.T) { // trang chứng chỉ và chống chèn markdown [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                                          // alice gọi
	RegisterIssuer(cross(cur), "Evil [click](https://phish.example)", "https://a.example") // tên người cấp chứa link lừa
	id := Issue(cross(cur), "Bob | <b>x</b>", "", "Gno *301*", hash)                       // tên người nhận chứa ký tự phá bảng và HTML [tự đặt]
	page := Render("check?id=" + strconv.Itoa(id))                                         // mở qua form tra cứu [tự đặt]
	uassert.True(t, strings.Contains(page, "**Valid.**"))                                  // kết luận hợp lệ hiện trước
	uassert.False(t, strings.Contains(page, "](https://phish.example)"))                   // link lừa không còn là link
	uassert.False(t, strings.Contains(page, "<b>x</b>"))                                   // HTML không lọt ra nguyên dạng
	uassert.False(t, strings.Contains(page, "Bob | "))                                     // dấu | không phá bảng
	uassert.True(t, strings.Contains(page, "Check the PDF you received"))                  // có hướng dẫn so file
	Revoke(cross(cur), id, "wrong name")                                                   // thu hồi
	page = Render("cert/" + strconv.Itoa(id))                                              // mở lại trang
	uassert.True(t, strings.Contains(page, "**Revoked.**"))                                // kết luận đã thu hồi
	uassert.True(t, strings.Contains(page, "wrong name"))                                  // có lý do
	uassert.True(t, strings.Contains(Render(""), "revoked."))                              // trang chủ có dòng thống kê
	uassert.True(t, strings.Contains(Render("issuer/"+alice.String()), "Certificates"))    // trang người cấp có bảng
} // hết test

func TestPlural(t *testing.T) { // số ít và số nhiều trên dòng thống kê [tự đặt]
	uassert.Equal(t, "1 issuer", plural(1, "issuer"))            // đúng 1 thì số ít
	uassert.Equal(t, "0 issuers", plural(0, "issuer"))           // 0 thì số nhiều
	uassert.Equal(t, "3 certificates", plural(3, "certificate")) // nhiều thì số nhiều
} // hết test
