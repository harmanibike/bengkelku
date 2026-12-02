import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import 'package:bengkelku_pos/core/auth/auth_session.dart';
import 'package:bengkelku_pos/core/database/app_database.dart';
import 'package:bengkelku_pos/features/assets/data/asset_inventory_repository.dart';

void main() {
  late Directory testDirectory;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    testDirectory = await Directory.systemTemp.createTemp('bengkelku_asset_test_');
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

  test('creates asset, records full cash acquisition, and calculates straight-line book value', () async {
    final repository = AssetInventoryRepository();
    final db = await AppDatabase.instance.database;
    final id = await repository.createAsset(
      name: 'Kompresor Bengkel',
      category: 'Peralatan Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: 1200000,
      residualValue: 120000,
      usefulLifeMonths: 36,
      acquiredAt: DateTime(2025, 1, 1).toIso8601String(),
      cashPaidNow: 1200000,
    );

    final asset = (await db.query('assets', where: 'id = ?', whereArgs: [id])).single;
    expect(asset['asset_code'], startsWith('AST-'));
    expect(await db.query('asset_events', where: 'asset_id = ?', whereArgs: [id]), hasLength(1));
    final cash = (await db.query('cash_transactions',
      where: "reference_type = 'asset_acquisition' AND reference_id = ?",
      whereArgs: [id])).single;
    expect(cash['transaction_type'], 'expense');
    expect(cash['amount'], 1200000);

    final value = await repository.getNetBookValue(asOf: DateTime(2026, 1, 1));
    expect(value, 840000);
    expect(await repository.getAccumulatedDepreciation(asOf: DateTime(2026, 1, 1)), 360000);
  });

  test('archiving hides an asset from active list but does not erase its balance sheet value', () async {
    final repository = AssetInventoryRepository();
    final id = await repository.createAsset(
      name: 'Kunci Torsi',
      category: 'Peralatan Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: 500000,
      usefulLifeMonths: 0,
    );
    final before = await repository.getNetBookValue();
    await repository.setActive(id, false, reason: 'Tidak dipakai sementara');
    expect(await repository.getAssets(), isEmpty);
    expect(await repository.getAssets(includeInactive: true), hasLength(1));
    expect(await repository.getNetBookValue(), before);
  });

  test('maintenance keeps history and records cash expense only for paid amount', () async {
    final repository = AssetInventoryRepository();
    final db = await AppDatabase.instance.database;
    final id = await repository.createAsset(
      name: 'Dongkrak Hidrolik',
      category: 'Peralatan Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: 2500000,
    );
    final maintenanceId = await repository.addMaintenance(
      assetId: id,
      maintenanceType: 'Perbaikan',
      serviceDate: DateTime(2026, 12, 1),
      cost: 150000,
      cashPaidNow: 150000,
      notes: 'Ganti seal',
    );
    expect(maintenanceId, greaterThan(0));
    expect(await repository.getMaintenance(id), hasLength(1));
    expect(await repository.getEvents(id), hasLength(2));
    final cash = (await db.query('cash_transactions',
      where: "reference_type = 'manual_cash' AND reference_id = ?",
      whereArgs: [maintenanceId])).single;
    expect(cash['amount'], 150000);
  });
}
