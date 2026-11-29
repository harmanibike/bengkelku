import 'package:flutter_test/flutter_test.dart';

import 'package:bengkelku_pos/features/purchases/data/purchase_quantity_converter.dart';

void main() {
  group('purchaseQuantityToBaseUnits', () {
    test('keeps ecer quantity in base units', () {
      expect(
        purchaseQuantityToBaseUnits(
          enteredQuantity: 10,
          packageMode: false,
          packageSize: 144,
        ),
        10,
      );
    });

    test('converts whole package count to base units', () {
      expect(
        purchaseQuantityToBaseUnits(
          enteredQuantity: 2,
          packageMode: true,
          packageSize: 144,
        ),
        288,
      );
    });

    test('does not convert when package size is invalid', () {
      expect(
        purchaseQuantityToBaseUnits(
          enteredQuantity: 3,
          packageMode: true,
          packageSize: 0,
        ),
        3,
      );
    });
  });
}
