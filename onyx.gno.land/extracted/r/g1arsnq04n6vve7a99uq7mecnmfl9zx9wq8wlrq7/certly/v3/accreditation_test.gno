package certly // test mã tự đặt và kiểm định có thể rút lại

import ( // thư viện dùng trong test
	"strconv" // đổi số sang chữ
	"strings" // xử lý chuỗi
	"testing" // thư viện test chuẩn

	"gno.land/p/nt/uassert/v0" // hàm kiểm tra tiện lợi
) // hết import

func TestRefLink(cur realm, t *testing.T) { // mã tự đặt: link biết trước khi cấp [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                                                                                            // alice là trường
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                                                     // đăng ký
	link := "ref/" + alice.String() + "/grb-2026-001"                                                                                        // link in lên PDF [tự đặt]
	uassert.True(t, strings.Contains(Render(link), "has not issued a certificate with that reference"))                                      // chưa cấp thì cảnh báo
	id := Issue(cross(cur), "grb-2026-001", "Bob", "", "Gno 701", hash)                                                                      // cấp [tự đặt]
	uassert.True(t, strings.Contains(Render(link), "# Certificate "+strconv.Itoa(id)+"\n"))                                                  // link mở đúng chứng chỉ
	uassert.AbortsWithMessage(t, cur, "ref already used by this issuer", func() { Issue(cross(cur), "grb-2026-001", "Eve", "", "T", "") })   // không dùng lại mã
	uassert.AbortsWithMessage(t, cur, "entry 2: ref already used by this issuer", func() { IssueBatch(cross(cur), "T", "dup|||A;dup|||B") }) // trùng ngay trong một lượt
	for _, bad := range []string{"", "UPPER", "a/b", "a b", "a)b", strings.Repeat("a", 41)} {                                                // các mã sai [tự đặt]
		uassert.AbortsWithMessage(t, cur, "ref must be 1 to 40 characters: a-z, 0-9 or -", func() { Issue(cross(cur), bad, "Eve", "", "T", "") }) // bị từ chối
	} // hết for
	uassert.AbortsWithMessage(t, cur, "entry 1: expected ref|wallet|hash|name", func() { IssueBatch(cross(cur), "T", "Lan,") }) // định dạng cũ bị từ chối
	testing.SetRealm(testing.NewUserRealm(carol))                                                                               // trường khác
	RegisterIssuer(cross(cur), "Carol School", "https://carol.example")                                                         // đăng ký
	Issue(cross(cur), "grb-2026-001", "Eve", "", "T", "")                                                                       // mã chỉ cần riêng trong từng người cấp
} // hết test

func TestWithdrawableAccreditation(cur realm, t *testing.T) { // rút kiểm định: cửa đóng, bằng vẫn còn [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                                                                                  // alice là trường
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                                           // đăng ký
	degree := Issue(cross(cur), "acc-1", "Bob", bob.String(), "Gno 801", "")                                                       // bằng của bob [tự đặt]
	uassert.False(t, HasCertUnder(bob, alice, dave, "Gno 801"))                                                                    // chưa kiểm định
	uassert.AbortsWithMessage(t, cur, "an issuer cannot accredit itself", func() { SetAccreditor(cross(cur), alice) })             // không tự kiểm định
	uassert.AbortsWithMessage(t, cur, "this accreditor has not accredited the caller", func() { SetAccreditor(cross(cur), dave) }) // không khai khống
	testing.SetRealm(testing.NewUserRealm(dave))                                                                                   // dave là đơn vị kiểm định
	RegisterIssuer(cross(cur), "Dave Board", "https://dave.example")                                                               // đăng ký
	lic := Issue(cross(cur), "lic-1", "Alice Academy", alice.String(), AccreditedTitle, "")                                        // công nhận trường [tự đặt]
	uassert.True(t, HasCertUnder(bob, alice, dave, "Gno 801"))                                                                     // cửa mở
	testing.SetRealm(testing.NewUserRealm(alice))                                                                                  // trường khai đơn vị kiểm định
	SetAccreditor(cross(cur), dave)                                                                                                // khai
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example/new")                                                       // sửa thông tin không làm mất kiểm định
	uassert.True(t, strings.Contains(Render("cert/"+strconv.Itoa(degree)), "Accredited by [Dave Board]"))                          // trang hiện được công nhận
	testing.SetRealm(testing.NewUserRealm(dave))                                                                                   // dave rút công nhận
	Revoke(cross(cur), lic, "failed inspection")                                                                                   // thu hồi giấy phép
	uassert.False(t, HasCertUnder(bob, alice, dave, "Gno 801"))                                                                    // cửa đóng ngay
	uassert.True(t, IsValid(degree))                                                                                               // bằng của bob vẫn còn hiệu lực
	uassert.True(t, HasCert(bob, alice, "Gno 801"))                                                                                // kiểm tra thường không đổi
	page := Render("cert/" + strconv.Itoa(degree))                                                                                 // đọc lại trang [tự đặt]
	uassert.True(t, strings.Contains(page, "**Accreditation withdrawn.**"))                                                        // cảnh báo rõ
	uassert.True(t, strings.Contains(page, "**Valid.**"))                                                                          // vẫn ghi còn hiệu lực
	uassert.True(t, strings.Contains(Render("issuer/"+alice.String()), "Withdrawn by [Dave Board]"))                               // trang trường cũng đổi
} // hết test
