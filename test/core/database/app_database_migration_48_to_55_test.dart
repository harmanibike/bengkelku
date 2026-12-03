import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory, OpenDatabaseOptions, Sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/database/app_database.dart';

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
        await Directory.systemTemp.createTemp('bengkelku_migration_48_55_');
    await databaseFactory.setDatabasesPath(testDirectory.path);
    pathProviderChannel.setMockMethodCallHandler((call) async => testDirectory.path);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    pathProviderChannel.setMockMethodCallHandler(null);
    if (await testDirectory.exists()) {
      await testDirectory.delete(recursive: true);
    }
  });

  test('upgrades a v48 database to v59 without changing existing transactions',
      () async {
    final legacyPath = '${testDirectory.path}/bengkelku_pos.db';
    final legacyDb = await databaseFactory.openDatabase(
      legacyPath,
      options: OpenDatabaseOptions(
        version: 48,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE products (
              id INTEGER PRIMARY KEY,
              name TEXT NOT NULL,
              stock INTEGER NOT NULL DEFAULT 0,
              track_stock INTEGER NOT NULL DEFAULT 1
            )
          ''');
          await db.execute('''
            CREATE TABLE purchases (
              id INTEGER PRIMARY KEY,
              invoice_number TEXT NOT NULL,
              total INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE purchase_items (
              id INTEGER PRIMARY KEY,
              purchase_id INTEGER NOT NULL,
              product_id INTEGER,
              product_name TEXT NOT NULL,
              quantity INTEGER NOT NULL,
              unit_cost INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE purchase_returns (
              id INTEGER PRIMARY KEY,
              purchase_id INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE sales (
              id INTEGER PRIMARY KEY,
              total INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE sale_items (
              id INTEGER PRIMARY KEY,
              sale_id INTEGER NOT NULL,
              product_id INTEGER,
              quantity INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE sale_return_items (
              id INTEGER PRIMARY KEY
            )
          ''');
          await db.execute('''
            CREATE TABLE service_order_items (
              id INTEGER PRIMARY KEY
            )
          ''');
          await db.execute('''
            CREATE TABLE stock_opname_items (
              id INTEGER PRIMARY KEY,
              product_id INTEGER,
              product_name TEXT NOT NULL,
              system_quantity INTEGER NOT NULL DEFAULT 0
            )
          ''');

          await db.insert('products', {
            'id': 7,
            'name': 'Ban dalam lama',
            'stock': 23,
            'track_stock': 1,
          });
          await db.insert('purchases', {
            'id': 11,
            'invoice_number': 'OLD-PUR-011',
            'total': 125000,
          });
          await db.insert('purchase_items', {
            'id': 12,
            'purchase_id': 11,
            'product_id': 7,
            'product_name': 'Ban dalam lama',
            'quantity': 5,
            'unit_cost': 25000,
          });
          await db.insert('sales', {'id': 21, 'total': 60000});
          await db.insert('sale_items', {
            'id': 22,
            'sale_id': 21,
            'product_id': 7,
            'quantity': 2,
          });
          await db.insert('stock_opname_items', {
            'id': 31,
            'product_id': 7,
            'product_name': 'Ban dalam lama',
            'system_quantity': 23,
          });
        },
      ),
    );
    await legacyDb.close();

    final upgradedDb = await AppDatabase.instance.database;

    expect(
      Sqflite.firstIntValue(await upgradedDb.rawQuery('PRAGMA user_version')),
       59,
    );
    expect(
      (await upgradedDb.query('products', where: 'id = ?', whereArgs: [7]))
          .single['stock'],
      23,
    );
    expect(
      (await upgradedDb.query('purchases', where: 'id = ?', whereArgs: [11]))
          .single['invoice_number'],
      'OLD-PUR-011',
    );
    expect(
      (await upgradedDb.query('purchase_items',
              where: 'id = ?', whereArgs: [12]))
          .single['quantity'],
      5,
    );
    expect(
      (await upgradedDb.query('sales', where: 'id = ?', whereArgs: [21]))
          .single['total'],
      60000,
    );
    expect(
      (await upgradedDb.query('sale_items', where: 'id = ?', whereArgs: [22]))
          .single['quantity'],
      2,
    );
    final saleItemColumns =
        (await upgradedDb.rawQuery('PRAGMA table_info(sale_items)'))
            .map((row) => row['name'])
            .toSet();
    expect(saleItemColumns, contains('variant_id'));


    final productColumns =
        (await upgradedDb.rawQuery('PRAGMA table_info(products)'))
            .map((row) => row['name'])
            .toSet();
    expect(productColumns, containsAll([
      'package_tracking_enabled',
      'package_unit_name',
      'package_size',
      'base_unit_name',
    ]));

    final opnameColumns =
        (await upgradedDb.rawQuery('PRAGMA table_info(stock_opname_items)'))
            .map((row) => row['name'])
            .toSet();
    expect(opnameColumns, containsAll([
      'package_tracking_enabled',
      'package_size',
      'package_unit_name',
      'base_unit_name',
      'system_sealed_package_count',
      'system_opened_package_quantity',
      'counted_sealed_package_count',
      'counted_opened_package_quantity',
    ]));

    final packageTables = await upgradedDb.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ("
      "'product_package_containers', 'product_package_events', "
      "'product_package_allocations', 'sale_return_package_allocations', "
      "'purchase_return_package_allocations', 'service_part_package_allocations')",
    );
    expect(packageTables, hasLength(6));
    expect(await upgradedDb.query('assets'), isEmpty);
    expect(await upgradedDb.query('asset_events'), isEmpty);
    expect(await upgradedDb.query('asset_maintenance'), isEmpty);
    final assetColumns = (await upgradedDb.rawQuery('PRAGMA table_info(assets)'))
        .map((row) => row['name']).toSet();
    expect(assetColumns, contains('is_sample'));
  });
}
