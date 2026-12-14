package certly // test các cải tiến: xác nhận, hồ sơ người nhận, so PDF, phân trang

import ( // thư viện dùng trong test
	"strconv" // đổi số sang chữ
	"strings" // xử lý chuỗi
	"testing" // thư viện test chuẩn

	"gno.land/p/nt/uassert/v0" // hàm kiểm tra tiện lợi
) // hết import

var dave = address("g1qhuef2450xh7g7na8s865nreu2xw8j84kgkvt5") // người nhận thứ hai, ví hợp lệ [tự đặt]

func TestAccept(cur realm, t *testing.T) { // người nhận xác nhận chứng chỉ [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                                                                      // alice cấp
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                               // đăng ký
	id := Issue(cross(cur), "t-9", "Bob", bob.String(), "Gno 501", "")                                                 // cấp cho bob [tự đặt]
	noWallet := Issue(cross(cur), "t-10", "Lan", "", "Gno 501", "")                                                    // cấp không gắn ví [tự đặt]
	uassert.AbortsWithMessage(t, cur, "only the recipient wallet can accept", func() { Accept(cross(cur), id) })       // người cấp không xác nhận thay được
	testing.SetRealm(testing.NewUserRealm(bob))                                                                        // bob gọi
	uassert.AbortsWithMessage(t, cur, "only the recipient wallet can accept", func() { Accept(cross(cur), noWallet) }) // chứng chỉ không gắn ví thì không ai xác nhận được
	Accept(cross(cur), id)                                                                                             // bob xác nhận
	uassert.True(t, mustCert(id).Accepted)                                                                             // đã ghi nhận
	uassert.AbortsWithMessage(t, cur, "already accepted", func() { Accept(cross(cur), id) })                           // gọi lặp bị từ chối
	uassert.True(t, strings.Contains(Render("cert/"+strconv.Itoa(id)), "Yes, signed by the recipient wallet"))         // trang hiện đã xác nhận
	testing.SetRealm(testing.NewUserRealm(alice))                                                                      // alice thu hồi một chứng chỉ khác của bob
	other := Issue(cross(cur), "t-11", "Bob", bob.String(), "Gno 502", "")                                             // chứng chỉ thứ hai [tự đặt]
	Revoke(cross(cur), other, "mistake")                                                                               // thu hồi
	testing.SetRealm(testing.NewUserRealm(bob))                                                                        // bob thử xác nhận
	uassert.AbortsWithMessage(t, cur, "certificate is revoked", func() { Accept(cross(cur), other) })                  // sai thời điểm: đã thu hồi
} // hết test

func TestHolderPageAndPaging(cur realm, t *testing.T) { // hồ sơ người nhận và phân trang [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                                                    // alice cấp
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                             // đăng ký
	uassert.True(t, strings.Contains(Render("holder/"+dave.String()), "No certificates are linked")) // ví chưa có gì
	first := 0                                                                                       // mã số chứng chỉ đầu tiên của dave [tự đặt]
	for i := 0; i < 21; i++ {                                                                        // cấp 21 chứng chỉ, vượt 1 trang
		id := Issue(cross(cur), "dave-"+strconv.Itoa(i), "Dave", dave.String(), "Course "+strconv.Itoa(i), "") // cấp từng cái [tự đặt]
		if i == 0 {                                                                                            // cái đầu tiên
			first = id // ghi lại
		} // hết if
	} // hết for
	page1 := Render("holder/" + dave.String())                                                                   // trang 1 [tự đặt]
	uassert.True(t, strings.Contains(page1, "Course 20"))                                                        // mới nhất ở trang 1
	uassert.False(t, strings.Contains(page1, ":cert/"+strconv.Itoa(first)+")"))                                  // cái cũ nhất không ở trang 1
	uassert.True(t, strings.Contains(page1, "[Older]"))                                                          // có link trang sau
	page2 := Render("holder/" + dave.String() + "?page=1")                                                       // trang 2 [tự đặt]
	uassert.True(t, strings.Contains(page2, ":cert/"+strconv.Itoa(first)+")"))                                   // cái cũ nhất ở trang 2
	uassert.True(t, strings.Contains(page2, "[Newer]"))                                                          // có link trang trước
	uassert.True(t, strings.Contains(Render("holder/"+dave.String()+"?page=9"), "No certificates on this page")) // trang trống
	uassert.True(t, strings.Contains(Render("issuer/"+alice.String()+"?page=1"), "[Newer]"))                     // trang người cấp cũng phân trang
	uassert.True(t, strings.Contains(Render("holder/g1bad"), "not a valid wallet address"))                      // địa chỉ sai
} // hết test

func TestVerifyForm(cur realm, t *testing.T) { // so mã băm PDF ngay trên trang [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                                                                                // alice cấp
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                                         // đăng ký
	id := Issue(cross(cur), "t-13", "Bob", "", "Gno 601", hash)                                                                  // chứng chỉ có mã băm [tự đặt]
	page := Render("cert/" + strconv.Itoa(id))                                                                                   // trang chứng chỉ [tự đặt]
	uassert.True(t, strings.Contains(page, "path=\"verify\""))                                                                   // có form so mã băm
	uassert.True(t, strings.Contains(page, "value=\""+strconv.Itoa(id)+"\" readonly=\"true\""))                                  // mã số điền sẵn
	uassert.True(t, strings.Contains(Render("verify?id="+strconv.Itoa(id)+"&hash="+hash), "The PDF matches"))                    // khớp
	uassert.True(t, strings.Contains(Render("verify?id="+strconv.Itoa(id)+"&hash="+strings.Repeat("cd", 32)), "does not match")) // không khớp
} // hết test
