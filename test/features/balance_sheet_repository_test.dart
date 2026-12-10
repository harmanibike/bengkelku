import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/assets/data/asset_inventory_repository.dart';
import 'package:bengkelku_pos/features/reports/data/balance_sheet_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory =
        await Directory.systemTemp.createTemp('bengkelku_balance_sheet_');
    await databaseFactory.setDatabasesPath(testDirectory.path);
    pathProviderChannel.setMockMethodCallHandler((call) async => testDirectory.path);
    AuthSession.instance.signIn({
      'id': 1,
      'role': 'admin',
      'display_name': 'Admin Pengujian',
    });
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    AuthSession.instance.signOut();
    pathProviderChannel.setMockMethodCallHandler(null);
    if (await testDirectory.exists()) {
      await testDirectory.delete(recursive: true);
    }
  });

  test('rejects opening accumulated depreciation above opening fixed asset cost', () async {
    final repository = BalanceSheetRepository();
    final opening = await repository.getOpeningBalances();
    opening['fixed_assets'] = 1000000;
    opening['depreciation'] = 1000001;

    await expectLater(
      repository.saveOpeningBalances(opening),
      throwsArgumentError,
    );

    expect((await repository.getOpeningBalances()).values, everyElement(0));

    final negativeOpening = await repository.getOpeningBalances();
    negativeOpening['cash'] = -1;
    await expectLater(
      repository.saveOpeningBalances(negativeOpening),
      throwsArgumentError,
    );
    expect((await repository.getOpeningBalances()).values, everyElement(0));
  });

  test(
    'asset acquisition moves cash into fixed assets and paid maintenance reduces equity equally',
    () async {
      final assets = AssetInventoryRepository();
      final balanceSheets = BalanceSheetRepository();

      final assetId = await assets.createAsset(
        name: 'Kompresor Neraca',
        category: 'Peralatan Bengkel',
        quantity: 1,
        unit: 'unit',
        acquisitionCost: 1200000,
        usefulLifeMonths: 0,
        cashPaidNow: 1200000,
      );
      await assets.addMaintenance(
        assetId: assetId,
        maintenanceType: 'Servis rutin',
        serviceDate: DateTime.now(),
        cost: 150000,
        cashPaidNow: 150000,
      );

      final balance = await balanceSheets.getBalanceSheet();

      expect(balance['cash'], -1350000);
      expect(balance['registered_asset_book_value'], 1200000);
      expect(balance['fixed_assets'], 1200000);
      expect(balance['retained_profit'], -150000);
      expect(balance['difference'], 0);
    },
  );

  test(
    'inventory valuation counts parent product and variant stock as separate stock pools',
    () async {
      final db = await AppDatabase.instance.database;
      final productId = await db.insert('products', {
        'name': 'Oli Multi Varian',
        'purchase_price': 100,
        'selling_price': 150,
        'stock': 100,
        'track_stock': 1,
        'is_active': 1,
      });
      final variantId = await db.insert('product_variants', {
        'product_id': productId,
        'name': 'Kemasan 0.8L',
        'purchase_price': 200,
        'selling_price': 250,
        'stock': 10,
        'track_stock': 1,
        'is_active': 1,
      });
      await db.insert('inventory_cost_batches', {
        'product_id': productId,
        'batch_code': 'PARENT-OPENING',
        'quantity_received': 100,
        'quantity_remaining': 100,
        'unit_cost': 100,
        'received_at': DateTime.now().toIso8601String(),
      });
      await db.insert('inventory_cost_batches', {
        'product_id': productId,
        'variant_id': variantId,
        'batch_code': 'VARIANT-OPENING',
        'quantity_received': 10,
        'quantity_remaining': 10,
        'unit_cost': 200,
        'received_at': DateTime.now().toIso8601String(),
      });

      final balance = await BalanceSheetRepository().getBalanceSheet();

      // Parent stock: 100 x Rp100; variant stock: 10 x Rp200.
      expect(balance['inventory'], 12000);
    },
  );
}
