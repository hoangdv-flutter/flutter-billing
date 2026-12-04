import 'package:in_app_purchase/in_app_purchase.dart';

/// Kết quả một lượt mua, phát ra trên [BillingRepository.purchaseResponseStream].
class PurchaseResponse {
  final PurState purchaseStatus;

  final String productID;

  /// Giao dịch thô của store — `null` với những response do lớp trên tự dựng.
  ///
  /// Có mặt từ 0.2.0 để app **xác minh ở server** được: [serverVerificationData]
  /// là thứ BE cần, và không có đường nào khác lấy nó ra mà không mở thêm một
  /// listener thứ hai trên `InAppPurchase.instance.purchaseStream` (hai listener
  /// sẽ tranh nhau gọi `completePurchase`).
  final PurchaseDetails? details;

  /// Mã lỗi của store (chỉ có khi [purchaseStatus] là [PurState.error]).
  ///
  /// Dùng để phân biệt "hết hạn thẻ" với "server từ chối giao dịch" — hai thứ
  /// cần hai câu báo lỗi khác nhau.
  final String? errorCode;

  /// Câu lỗi store trả về, đã có sẵn ngôn ngữ của máy.
  final String? errorMessage;

  /// Exception gốc khi lỗi đến từ code chứ không phải từ store (vd
  /// [BillingErrorCode.completeFailed], [BillingErrorCode.streamError]) — để
  /// app log được mã lỗi thật thay vì chỉ một chuỗi.
  final Object? cause;

  PurchaseResponse.error(
    this.productID, {
    this.details,
    this.errorCode,
    this.errorMessage,
    this.cause,
  }) : purchaseStatus = PurState.error;

  PurchaseResponse.purchased(this.productID, {this.details})
      : purchaseStatus = PurState.purchased,
        errorCode = null,
        errorMessage = null,
        cause = null;

  PurchaseResponse.pending(this.productID, {this.details})
      : purchaseStatus = PurState.pending,
        errorCode = null,
        errorMessage = null,
        cause = null;

  /// Người dùng tự đóng luồng thanh toán — **không phải lỗi**, đừng hiện dialog.
  PurchaseResponse.cancelled(this.productID, {this.details})
      : purchaseStatus = PurState.cancelled,
        errorCode = null,
        errorMessage = null,
        cause = null;

  PurchaseResponse({
    required this.purchaseStatus,
    required this.productID,
    this.details,
    this.errorCode,
    this.errorMessage,
    this.cause,
  });

  bool get isSuccess => purchaseStatus == PurState.purchased;

  /// Bằng chứng để **server** xác minh giao dịch.
  ///
  /// - iOS / StoreKit 2: chuỗi **JWS** Apple ký (`jwsRepresentation`).
  /// - Android: `purchaseToken` của Play.
  ///
  /// Gửi nguyên văn lên BE. **Đừng** tự parse rồi tin nội dung ở client — giá
  /// trị của nó nằm đúng ở chỗ chỉ server mới kiểm được chữ ký.
  String? get serverVerificationData =>
      details?.verificationData.serverVerificationData;

  /// Id giao dịch của store — dùng để log/đối soát, KHÔNG dùng thay xác minh.
  String? get transactionId => details?.purchaseID;

  /// Giao dịch này là **khôi phục** lại quyền đã mua trước đó.
  bool get isRestored => details?.status == PurchaseStatus.restored;
}

enum PurState { pending, purchased, cancelled, error }

/// Mã lỗi do chính `flutter_billing` đặt vào [PurchaseResponse.errorCode].
/// Mã khác là của store (`IAPError.code`).
abstract final class BillingErrorCode {
  /// `SignatureChecker` đã đăng ký báo chữ ký APK sai. Giao dịch đã đóng.
  static const invalidSignature = 'invalid_signature';

  /// `PurchaseVerifier` trả `rejected`. Giao dịch đã đóng.
  static const serverRejected = 'server_rejected';

  /// `PurchaseVerifier` trả `unavailable` (hoặc ném). Giao dịch **chưa** đóng
  /// — store sẽ phát lại.
  static const verifyUnavailable = 'verify_unavailable';

  /// Đã công nhận quyền nhưng `completePurchase` lỗi/quá `storeTimeout`. Phát
  /// **sau** `purchased` của cùng giao dịch; store sẽ phát lại nó để đóng lần
  /// nữa.
  static const completeFailed = 'complete_failed';

  /// `purchaseStream` báo lỗi. `productID` rỗng, lỗi gốc ở `cause`.
  static const streamError = 'stream_error';

  /// Xử lý một giao dịch ném exception ngoài dự kiến. Lỗi gốc ở `cause`.
  static const handleFailed = 'handle_failed';
}
