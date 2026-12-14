// PKGPATH: gno.land/r/test
package test // kịch bản chạy toàn luồng như một giao dịch thật, không cần deploy [tự đặt]

import ( // thư viện dùng trong kịch bản
	"strings" // xử lý chuỗi

	"gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3" // realm Certly
) // hết import

func main(cur realm) { // điểm bắt đầu kịch bản; realm gno.land/r/test đóng vai người cấp và người nhận
	me := cur.Address().String()                                                                                 // địa chỉ của realm test [tự đặt]
	hash := strings.Repeat("ab", 32)                                                                             // mã băm mẫu [tự đặt]
	certly.RegisterIssuer(cross(cur), "Flow Academy", "https://flow.example")                                    // bước 1: đăng ký
	id := certly.Issue(cross(cur), "flow-1", "Me", me, "Flow 101", hash)                                         // bước 2: cấp cho chính mình [tự đặt]
	ids := certly.IssueBatch(cross(cur), "Flow Workshop", "w-1|||Lan;w-2|||Minh")                                // bước 3: cấp hàng loạt [tự đặt]
	certly.Revoke(cross(cur), 2, "demo revoke")                                                                  // bước 4: thu hồi số 2
	certly.Accept(cross(cur), id)                                                                                // bước 5: người nhận xác nhận
	println("issued:", id, ids)                                                                                  // in mã số đã cấp
	println("valid 1:", certly.IsValid(1), "valid 2:", certly.IsValid(2))                                        // số 1 còn, số 2 đã thu hồi
	println("pdf match:", certly.VerifyFile(1, hash))                                                            // mã băm khớp
	println("has cert:", certly.HasCert(address(me), address(me), "Flow 101"))                                   // realm khác kiểm tra được
	println("home stats:", strings.Contains(certly.Render(""), "3 certificates issued by 1 issuer, 1 revoked.")) // dòng thống kê đúng số ít, số nhiều
	println("accepted shown:", strings.Contains(certly.Render("cert/1"), "Yes, signed by the recipient wallet")) // trang hiện đã xác nhận
} // hết main

// Output:
// issued: 1 2,3
// valid 1: true valid 2: false
// pdf match: true
// has cert: true
// home stats: true
// accepted shown: true

// Events:
// [
//   {
//     "type": "IssuerRegistered",
//     "attrs": [
//       {
//         "key": "issuer",
//         "value": "g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc"
//       },
//       {
//         "key": "name",
//         "value": "Flow Academy"
//       }
//     ],
//     "pkg_path": "gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3"
//   },
//   {
//     "type": "CertIssued",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "ref",
//         "value": "flow-1"
//       },
//       {
//         "key": "issuer",
//         "value": "g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc"
//       },
//       {
//         "key": "recipient",
//         "value": "g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc"
//       }
//     ],
//     "pkg_path": "gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3"
//   },
//   {
//     "type": "CertIssued",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "2"
//       },
//       {
//         "key": "ref",
//         "value": "w-1"
//       },
//       {
//         "key": "issuer",
//         "value": "g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc"
//       },
//       {
//         "key": "recipient",
//         "value": ""
//       }
//     ],
//     "pkg_path": "gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3"
//   },
//   {
//     "type": "CertIssued",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "3"
//       },
//       {
//         "key": "ref",
//         "value": "w-2"
//       },
//       {
//         "key": "issuer",
//         "value": "g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc"
//       },
//       {
//         "key": "recipient",
//         "value": ""
//       }
//     ],
//     "pkg_path": "gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3"
//   },
//   {
//     "type": "CertRevoked",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "2"
//       },
//       {
//         "key": "issuer",
//         "value": "g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc"
//       }
//     ],
//     "pkg_path": "gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3"
//   },
//   {
//     "type": "CertAccepted",
//     "attrs": [
//       {
//         "key": "id",
//         "value": "1"
//       },
//       {
//         "key": "recipient",
//         "value": "g148esskg7wzxxw6axwv4j5nkgjzdp6v4zmy3pwc"
//       }
//     ],
//     "pkg_path": "gno.land/r/g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7/certly/v3"
//   }
// ]
