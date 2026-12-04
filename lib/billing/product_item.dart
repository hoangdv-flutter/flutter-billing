import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';

class ProductItem {
  final String label;
  int? saleOff;
  final ProductDetails productDetail;

  /// Ưu đãi khuyến mãi App Store (StoreKit 2) áp cho lượt mua, kèm chữ ký do
  /// server của app ký. `null` = mua giá thường (introductory offer, nếu người
  /// dùng còn quyền, Apple tự áp).
  ///
  /// Android không cần trường này: offer của Play đã nằm trong
  /// `GooglePlayProductDetails.offerToken` của chính [productDetail].
  final SK2PromotionalOffer? promotionalOffer;

  ProductItem({
    required this.label,
    this.saleOff,
    required this.productDetail,
    this.promotionalOffer,
  });
}
