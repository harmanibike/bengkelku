import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/products/data/product_package_stock_repository.dart';
import 'package:bengkelku_pos/features/products/data/product_repository.dart';
import 'package:bengkelku_pos/features/products/data/stock_opname_repository.dart';
import 'package:bengkelku_pos/features/sales/data/sale_repository.dart';
import 'package:bengkelku_pos/features/sales/data/sale_return_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory = await Directory.systemTemp.createTemp('bengkelku_package_test_');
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

  Future<int> createProduct({required int stock}) async {
    final db = await AppDatabase.instance.database;
    return db.insert('products', {
      'name': 'Kabel Rem Uji Kemasan',
      'selling_price': 5000,
      'purchase_price': 2000,
      'stock': stock,
      'track_stock': 1,
      'is_active': 1,
    });
  }

  test('fresh schema keeps package tracking disabled for existing products', () async {
    final productId = await createProduct(stock: 792);
    final db = await AppDatabase.instance.database;

    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    final version = (await db.rawQuery('PRAGMA user_version')).single;

    expect(AppDatabase.currentVersion, 59);
    expect(version['user_version'], 58);
    expect(product['package_tracking_enabled'], 0);
    expect(product['package_unit_name'], isNull);
    expect(await db.query('product_package_containers'), isEmpty);
    expect(await db.query('product_package_events'), isEmpty);
  });

  test('activation records sealed packages and opened remainder without changing stock', () async {
    final productId = await createProduct(stock: 792);
    final repository = ProductPackageStockRepository();

    await repository.activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 72,
      confirmPhysicalCount: true,
    );

    final db = await AppDatabase.instance.database;
    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    final containers = await db.query(
      'product_package_containers',
      where: 'product_id = ?',
      whereArgs: [productId],
      orderBy: 'id',
    );
    final summary = await repository.getSummary(productId);

    expect(product['stock'], 792);
    expect(product['package_tracking_enabled'], 1);
    expect(product['package_unit_name'], 'gross');
    expect(product['package_size'], 144);
    expect(product['base_unit_name'], 'biji');
    expect(containers, hasLength(6));
    expect(containers.where((row) => row['status'] == 'sealed'), hasLength(5));
    expect(containers.where((row) => row['status'] == 'open').single['quantity_remaining'], 72);
    expect(summary['sealed_package_count'], 5);
    expect(summary['opened_package_quantity'], 72);
    expect(summary['physical_quantity'], 792);
    expect(summary['is_reconciled'], isTrue);
    expect(
      await db.query(
        'product_package_events',
        where: 'product_id = ?',
        whereArgs: [productId],
      ),
      hasLength(2),
    );
  });


  test('sale consumes opened package first and keeps physical ledger reconciled', () async {
    final productId = await createProduct(stock: 792);
    final packageRepository = ProductPackageStockRepository();
    await packageRepository.activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 72,
      confirmPhysicalCount: true,
    );
    final db = await AppDatabase.instance.database;
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'TEST-SALE-1',
      'quantity_received': 792,
      'quantity_remaining': 792,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });

    await SaleRepository().checkout(
      items: [{'product_id': productId, 'quantity': 10, 'unit_price': 5000}],
      paid: 50000,
    );

    final product = (await db.query('products',
      where: 'id = ?', whereArgs: [productId], limit: 1)).single;
    final open = (await db.query('product_package_containers',
      where: "product_id = ? AND status = 'open'",
      whereArgs: [productId])).single;
    final summary = await packageRepository.getSummary(productId);
    expect(product['stock'], 782);
    expect(open['quantity_remaining'], 62);
    expect(summary['sealed_package_count'], 5);
    expect(summary['physical_quantity'], 782);
    expect(summary['is_reconciled'], isTrue);
    expect(await db.query('product_package_allocations'), hasLength(1));
  });


  test('partial sale return restores quantity to its original open package', () async {
    final productId = await createProduct(stock: 792);
    final packageRepository = ProductPackageStockRepository();
    await packageRepository.activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 72,
      confirmPhysicalCount: true,
    );
    final db = await AppDatabase.instance.database;
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'TEST-SALE-RETURN',
      'quantity_received': 792,
      'quantity_remaining': 792,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });
    final saleId = await SaleRepository().checkout(
      items: [{'product_id': productId, 'quantity': 10, 'unit_price': 5000}],
      paid: 50000,
    );
    final saleItem = (await db.query('sale_items',
      where: 'sale_id = ?', whereArgs: [saleId], limit: 1)).single;

    await SaleReturnRepository().createReturn(
      saleId: saleId,
      items: [{'sale_item_id': saleItem['id'], 'quantity': 2}],
      refundAmount: 10000,
    );

    final summary = await packageRepository.getSummary(productId);
    expect(summary['opened_package_quantity'], 64);
    expect(summary['physical_quantity'], 784);
    expect(summary['is_reconciled'], isTrue);
    final allocation = (await db.query('product_package_allocations')).single;
    expect(allocation['returned_quantity'], 2);
    expect(await db.query('sale_return_package_allocations'), hasLength(1));
  });

  test('sale opens next sealed package automatically and cancellation restores it', () async {
    final productId = await createProduct(stock: 792);
    final packageRepository = ProductPackageStockRepository();
    await packageRepository.activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 72,
      confirmPhysicalCount: true,
    );
    final db = await AppDatabase.instance.database;
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'TEST-SALE-2',
      'quantity_received': 792,
      'quantity_remaining': 792,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });

    final saleId = await SaleRepository().checkout(
      items: [{'product_id': productId, 'quantity': 80, 'unit_price': 5000}],
      paid: 400000,
    );

    var summary = await packageRepository.getSummary(productId);
    expect(summary['sealed_package_count'], 4);
    expect(summary['opened_package_quantity'], 136);
    expect(summary['physical_quantity'], 712);
    expect(summary['is_reconciled'], isTrue);

    await SaleRepository().cancelSale(id: saleId, reason: 'Tes pemulihan kemasan');
    summary = await packageRepository.getSummary(productId);
    expect(summary['sealed_package_count'], 5);
    expect(summary['opened_package_quantity'], 72);
    expect(summary['physical_quantity'], 792);
    expect(summary['is_reconciled'], isTrue);
  });

  test('activation rejects a physical count that differs from system stock atomically', () async {
    final productId = await createProduct(stock: 792);
    final repository = ProductPackageStockRepository();

    await expectLater(
      repository.activate(
        productId: productId,
        packageUnitName: 'gross',
        packageSize: 144,
        baseUnitName: 'biji',
        sealedPackageCount: 5,
        openedPackageQuantity: 71,
        confirmPhysicalCount: true,
      ),
      throwsA(isA<StateError>()),
    );

    final db = await AppDatabase.instance.database;
    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['stock'], 792);
    expect(product['package_tracking_enabled'], 0);
    expect(await db.query('product_package_containers'), isEmpty);
    expect(await db.query('product_package_events'), isEmpty);
  });

  test('manual adjustment keeps package ledger reconciled for sealed and loose receipts', () async {
    final productId = await createProduct(stock: 792);
    final packages = ProductPackageStockRepository();
    await packages.activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 72,
      confirmPhysicalCount: true,
    );
    await ProductRepository().adjustStock(
      productId: productId,
      quantity: 156,
      isStockIn: true,
      sealedPackageCount: 1,
      looseQuantity: 12,
      notes: 'Koreksi penerimaan fisik',
    );
    var summary = await packages.getSummary(productId);
    expect(summary['sealed_package_count'], 6);
    expect(summary['opened_package_quantity'], 84);
    expect(summary['physical_quantity'], 948);
    expect(summary['is_reconciled'], isTrue);

    await ProductRepository().adjustStock(
      productId: productId,
      quantity: 80,
      isStockIn: false,
      notes: 'Barang rusak',
    );
    summary = await packages.getSummary(productId);
    expect(summary['sealed_package_count'], 6);
    expect(summary['opened_package_quantity'], 4);
    expect(summary['physical_quantity'], 868);
    expect(summary['is_reconciled'], isTrue);
    final events = await (await AppDatabase.instance.database).query(
      'product_package_events',
      where: 'product_id=? AND event_type LIKE ?',
      whereArgs: [productId, 'manual_adjustment%'],
    );
    expect(events, isNotEmpty);
  });

  test('stock opname captures and reconciles package counts', () async {
    final productId = await createProduct(stock: 792);
    final db = await AppDatabase.instance.database;
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'OPNAME-PACKAGE-TEST',
      'quantity_received': 792,
      'quantity_remaining': 792,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });
    final packages = ProductPackageStockRepository();
    await packages.activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 72,
      confirmPhysicalCount: true,
    );
    final opname = StockOpnameRepository();
    final sessionId = await opname.createSession();
    final items = await opname.getItems(sessionId);
    final item = items.singleWhere((row) => row['product_id'] == productId);
    expect(item['package_tracking_enabled'], 1);
    expect(item['system_sealed_package_count'], 5);
    expect(item['system_opened_package_quantity'], 72);

    await opname.setCount(
      item['id'] as int,
      656,
      sealedPackageCount: 4,
      openedPackageQuantity: 80,
    );
    await opname.applySession(sessionId);

    final product = (await db.query('products',
      where: 'id=?', whereArgs: [productId], limit: 1)).single;
    final summary = await packages.getSummary(productId);
    expect(product['stock'], 656);
    expect(summary['sealed_package_count'], 4);
    expect(summary['opened_package_quantity'], 80);
    expect(summary['physical_quantity'], 656);
    expect(summary['is_reconciled'], isTrue);
    expect(await db.query('stock_movements',
      where: "reference_type='stock_opname' AND reference_id=?",
      whereArgs: [sessionId]), hasLength(1));
  });

  test('activation requires explicit confirmation and admin permission', () async {
    final productId = await createProduct(stock: 144);
    final repository = ProductPackageStockRepository();

    await expectLater(
      repository.activate(
        productId: productId,
        packageUnitName: 'bungkus',
        packageSize: 144,
        baseUnitName: 'biji',
        sealedPackageCount: 1,
        openedPackageQuantity: 0,
        confirmPhysicalCount: false,
      ),
      throwsA(isA<StateError>()),
    );

    AuthSession.instance.signIn({
      'id': 2,
      'role': 'cashier',
      'display_name': 'Kasir Pengujian',
    });
    await expectLater(
      repository.activate(
        productId: productId,
        packageUnitName: 'bungkus',
        packageSize: 144,
        baseUnitName: 'biji',
        sealedPackageCount: 1,
        openedPackageQuantity: 0,
        confirmPhysicalCount: true,
      ),
      throwsA(isA<StateError>()),
    );

    final db = await AppDatabase.instance.database;
    final product = (await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    )).single;
    expect(product['package_tracking_enabled'], 0);
    expect(await db.query('product_package_containers'), isEmpty);
  });

  test('summary marks an enabled package ledger out of sync with canonical stock', () async {
    final productId = await createProduct(stock: 144);
    final repository = ProductPackageStockRepository();

    await repository.activate(
      productId: productId,
      packageUnitName: 'bungkus',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 1,
      openedPackageQuantity: 0,
      confirmPhysicalCount: true,
    );

    final db = await AppDatabase.instance.database;
    await db.update(
      'products',
      {'stock': 143},
      where: 'id = ?',
      whereArgs: [productId],
    );

    final summary = await repository.getSummary(productId);
    expect(summary['physical_quantity'], 144);
    expect(summary['is_reconciled'], isFalse);
  });

  test('return from a sale created before package activation is recorded as loose stock', () async {
    final productId = await createProduct(stock: 792);
    final db = await AppDatabase.instance.database;
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'TEST-LEGACY-RETURN',
      'quantity_received': 792,
      'quantity_remaining': 792,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });
    final saleId = await SaleRepository().checkout(
      items: [{'product_id': productId, 'quantity': 10, 'unit_price': 5000}],
      paid: 50000,
    );
    final saleItem = (await db.query('sale_items',
      where: 'sale_id = ?', whereArgs: [saleId], limit: 1)).single;

    // Aktivasi dilakukan setelah penjualan lama; jumlah fisik dicocokkan
    // dengan stok yang tersisa saat aktivasi.
    await ProductPackageStockRepository().activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 62,
      confirmPhysicalCount: true,
    );
    await SaleReturnRepository().createReturn(
      saleId: saleId,
      items: [{'sale_item_id': saleItem['id'], 'quantity': 2}],
      refundAmount: 10000,
    );

    final summary = await ProductPackageStockRepository().getSummary(productId);
    expect(summary['sealed_package_count'], 5);
    expect(summary['opened_package_quantity'], 64);
    expect(summary['physical_quantity'], 784);
    expect(summary['is_reconciled'], isTrue);
    final legacyReturnContainers = await db.query('product_package_containers',
      where: "product_id = ? AND status = 'open' AND quantity_remaining = 2",
      whereArgs: [productId]);
    expect(legacyReturnContainers, hasLength(1));
    expect(await db.query('product_package_events',
      where: "product_id = ? AND event_type = 'legacy_sale_return_restore'",
      whereArgs: [productId]), hasLength(1));
  });


  test('cancelling a sale created before package activation restores loose package ledger', () async {
    final productId = await createProduct(stock: 792);
    final db = await AppDatabase.instance.database;
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'TEST-LEGACY-CANCEL',
      'quantity_received': 792,
      'quantity_remaining': 792,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });
    final saleId = await SaleRepository().checkout(
      items: [{'product_id': productId, 'quantity': 10, 'unit_price': 5000}],
      paid: 50000,
    );

    await ProductPackageStockRepository().activate(
      productId: productId,
      packageUnitName: 'gross',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 5,
      openedPackageQuantity: 62,
      confirmPhysicalCount: true,
    );
    await SaleRepository().cancelSale(id: saleId, reason: 'Uji pembatalan penjualan lama');

    final summary = await ProductPackageStockRepository().getSummary(productId);
    expect(summary['physical_quantity'], 792);
    expect(summary['is_reconciled'], isTrue);
    expect(summary['opened_package_quantity'], 72);
    expect(await db.query('product_package_events',
      where: "product_id = ? AND event_type = 'legacy_sale_cancel_restore'",
      whereArgs: [productId]), hasLength(1));
  });


  test('deleting an unpaid dummy sale restores and removes package allocations', () async {
    final productId = await createProduct(stock: 144);
    final packageRepository = ProductPackageStockRepository();
    await packageRepository.activate(
      productId: productId,
      packageUnitName: 'bungkus',
      packageSize: 144,
      baseUnitName: 'biji',
      sealedPackageCount: 1,
      openedPackageQuantity: 0,
      confirmPhysicalCount: true,
    );
    final db = await AppDatabase.instance.database;
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'TEST-DUMMY-DELETE',
      'quantity_received': 144,
      'quantity_remaining': 144,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });
    final customerId = await db.insert('customers', {
      'name': 'Pelanggan Uji',
      'phone': '081234567890',
      'created_at': DateTime.now().toIso8601String(),
    });
    final saleId = await SaleRepository().checkout(
      items: [{'product_id': productId, 'quantity': 10, 'unit_price': 5000}],
      paid: 0,
      customerId: customerId,
      customerName: 'Pelanggan Uji',
    );
    await SaleRepository().deleteDummySale(saleId);

    final summary = await packageRepository.getSummary(productId);
    expect(summary['sealed_package_count'], 1);
    expect(summary['physical_quantity'], 144);
    expect(summary['is_reconciled'], isTrue);
    expect(await db.query('product_package_allocations'), isEmpty);
    expect(await db.query('sale_items'), isEmpty);
  });


  test('deleting an unpaid dummy sale restores tracked package containers', () async {
    final productId = await createProduct(stock: 20);
    final packages = ProductPackageStockRepository();
    await packages.activate(
      productId: productId,
      packageUnitName: 'pak',
      packageSize: 10,
      baseUnitName: 'pcs',
      sealedPackageCount: 2,
      openedPackageQuantity: 0,
      confirmPhysicalCount: true,
    );
    final db = await AppDatabase.instance.database;
    final customerId = await db.insert('customers', {'name': 'Pelanggan Uji'});
    await db.insert('inventory_cost_batches', {
      'product_id': productId,
      'batch_code': 'TEST-DUMMY-SALE',
      'quantity_received': 20,
      'quantity_remaining': 20,
      'unit_cost': 2000,
      'received_at': DateTime.now().toIso8601String(),
    });

    final saleId = await SaleRepository().checkout(
      items: [{'product_id': productId, 'quantity': 3, 'unit_price': 5000}],
      paid: 0,
      customerId: customerId,
    );

    var summary = await packages.getSummary(productId);
    expect(summary['physical_quantity'], 17);
    expect(summary['sealed_package_count'], 1);
    expect(summary['opened_package_quantity'], 7);

    await SaleRepository().deleteDummySale(saleId);

    final product = (await db.query('products',
      where: 'id = ?', whereArgs: [productId], limit: 1)).single;
    summary = await packages.getSummary(productId);
    expect(product['stock'], 20);
    expect(summary['physical_quantity'], 20);
    expect(summary['sealed_package_count'], 2);
    expect(summary['opened_package_quantity'], 0);
    expect(summary['is_reconciled'], isTrue);
    expect(await db.query('sales', where: 'id = ?', whereArgs: [saleId]), isEmpty);
    expect(await db.query('product_package_allocations',
      where: 'sale_id = ?', whereArgs: [saleId]), isEmpty);
  });

}
