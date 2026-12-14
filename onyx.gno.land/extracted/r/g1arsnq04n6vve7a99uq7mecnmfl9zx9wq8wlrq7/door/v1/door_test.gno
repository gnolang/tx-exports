package door // test cánh cửa dùng realm Certly thật

import ( // thư viện dùng trong test
	"strings" // xử lý chuỗi
	"testing" // thư viện test chuẩn

	"gno.land/p/nt/uassert/v0"                                      // hàm kiểm tra tiện lợi
	"gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3" // realm Certly
) // hết import

var ( // các ví giả dùng trong test
	school  = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5") // trường [tự đặt]
	learner = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5") // học viên [tự đặt]
) // hết var

func TestDoorFollowsAccreditation(cur realm, t *testing.T) { // đóng, mở, rồi đóng khi rút kiểm định [tự đặt]
	closed := "door is closed: you need a valid \"" + Title + "\" certificate from a school our accreditor stands behind" // thông báo khi đóng [tự đặt]
	page := "check?holder=" + learner.String() + "&school=" + school.String()                                             // trang kiểm tra [tự đặt]
	testing.SetRealm(testing.NewUserRealm(school))                                                                        // trường
	certly.RegisterIssuer(cross(cur), "School", "https://school.example")                                                 // đăng ký
	certly.Issue(cross(cur), "s-1", "Lan", learner.String(), Title, "")                                                   // cấp bằng
	testing.SetRealm(testing.NewUserRealm(learner))                                                                       // học viên
	uassert.AbortsWithMessage(t, cur, closed, func() { Enter(cross(cur), school) })                                       // có bằng nhưng trường chưa kiểm định
	uassert.True(t, strings.Contains(Render(page), "**Closed.**"))                                                        // trang báo đóng
	testing.SetRealm(testing.NewUserRealm(Accreditor))                                                                    // đơn vị kiểm định
	certly.RegisterIssuer(cross(cur), "Board", "https://board.example")                                                   // đăng ký
	lic := certly.Issue(cross(cur), "l-1", "School", school.String(), certly.AccreditedTitle, "")                         // công nhận trường [tự đặt]
	testing.SetRealm(testing.NewUserRealm(learner))                                                                       // học viên quay lại
	Enter(cross(cur), school)                                                                                             // vào được
	uassert.Equal(t, 1, guests.Size())                                                                                    // có trong sổ khách
	uassert.True(t, strings.Contains(Render(page), "**Open.**"))                                                          // trang báo mở
	testing.SetRealm(testing.NewUserRealm(school))                                                                        // trường không có bằng
	uassert.AbortsWithMessage(t, cur, closed, func() { Enter(cross(cur), school) })                                       // người khác không vào được
	testing.SetRealm(testing.NewUserRealm(Accreditor))                                                                    // rút công nhận
	certly.Revoke(cross(cur), lic, "failed inspection")                                                                   // thu hồi giấy phép
	testing.SetRealm(testing.NewUserRealm(learner))                                                                       // học viên thử lại
	uassert.AbortsWithMessage(t, cur, closed, func() { Enter(cross(cur), school) })                                       // cửa đóng ngay
	uassert.True(t, strings.Contains(Render(page), "**Closed.**"))                                                        // trang báo đóng
	uassert.True(t, strings.Contains(Render("check?holder=x"), "two valid wallet addresses"))                             // nhập sai
} // hết test
