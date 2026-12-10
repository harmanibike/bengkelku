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

  test('loads complete zero-cost sample inventory without affecting cash or balance sheet and removes only samples', () async {
    final repository = AssetInventoryRepository();
    final db = await AppDatabase.instance.database;
    final realId = await repository.createAsset(
      name: 'Inventaris Asli Bengkel',
      category: 'Peralatan Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: 0,
      notes: 'Data asli, bukan contoh.',
    );

    final inserted = await repository.seedExampleData();
    expect(inserted, 12);
    expect(await repository.seedExampleData(), 0);
    expect(await repository.getSampleCount(), 12);

    final samples = await db.query('assets', where: 'is_sample = 1');
    expect(samples, hasLength(12));
    expect(samples.every((row) => row['acquisition_cost'] == 0), isTrue);
    expect(samples.every((row) => row['residual_value'] == 0), isTrue);
    expect(samples.every((row) => row['useful_life_months'] == 0), isTrue);
    expect(await db.query('asset_events', where: 'notes LIKE ?', whereArgs: ['%DATA CONTOH%']), hasLength(12));
    expect(await db.query('asset_maintenance', where: 'asset_id IN (SELECT id FROM assets WHERE is_sample = 1)'), isNotEmpty);
    expect(await db.query('cash_transactions', where: "reference_type = 'asset_acquisition'"), isEmpty);
    expect(await repository.getNetBookValue(), 0);
    expect(await repository.getAccumulatedDepreciation(), 0);

    final removed = await repository.deleteSampleData();
    expect(removed, 12);
    expect(await repository.getSampleCount(), 0);
    expect(await db.query('assets', where: 'id = ?', whereArgs: [realId]), hasLength(1));
    expect(await db.query('asset_events', where: 'asset_id IN (SELECT id FROM assets WHERE is_sample = 1)'), isEmpty);
  });

  test('editing sample acquisition value converts it to a real asset and protects it from sample cleanup', () async {
    final repository = AssetInventoryRepository();
    final db = await AppDatabase.instance.database;
    expect(await repository.seedExampleData(), 12);
    final sample = (await db.query('assets',
      where: "is_sample = 1 AND name = ?", whereArgs: ['Kompresor Angin'])).single;
    final id = (sample['id'] as num).toInt();

    await repository.updateAsset(
      id: id,
      name: sample['name'].toString(),
      category: sample['category'].toString(),
      quantity: (sample['quantity'] as num).toInt(),
      unit: sample['unit'].toString(),
      acquisitionCost: 2400000,
      residualValue: 0,
      usefulLifeMonths: 0,
      brand: sample['brand']?.toString(),
      model: sample['model']?.toString(),
      serialNumber: sample['serial_number']?.toString(),
      location: sample['location']?.toString(),
      conditionStatus: sample['condition_status'].toString(),
      usageStatus: sample['usage_status'].toString(),
      notes: sample['notes']?.toString(),
    );

    final converted = (await db.query('assets', where: 'id = ?', whereArgs: [id])).single;
    expect(converted['is_sample'], 0);
    expect(converted['acquisition_cost'], 2400000);
    expect(await repository.getSampleCount(), 11);
    expect(await repository.getNetBookValue(), 2400000);
    expect(await db.query('asset_events',
      where: "asset_id = ? AND event_type = 'converted_to_real'", whereArgs: [id]), hasLength(1));
    expect(await db.query('cash_transactions',
      where: "reference_type = 'asset_acquisition' AND reference_id = ?", whereArgs: [id]), isEmpty);

    expect(await repository.deleteSampleData(), 11);
    expect(await db.query('assets', where: 'id = ?', whereArgs: [id]), hasLength(1));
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

  test('prevents direct accounting value edits on a registered asset', () async {
    final repository = AssetInventoryRepository();
    final id = await repository.createAsset(
      name: 'Mesin Kompresor',
      category: 'Mesin Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: 2000000,
      residualValue: 200000,
      usefulLifeMonths: 48,
    );

    Future<void> update({
      int acquisitionCost = 2000000,
      int residualValue = 200000,
      int usefulLifeMonths = 48,
    }) => repository.updateAsset(
      id: id,
      name: 'Mesin Kompresor',
      category: 'Mesin Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: acquisitionCost,
      residualValue: residualValue,
      usefulLifeMonths: usefulLifeMonths,
      conditionStatus: 'good',
      usageStatus: 'available',
    );

    await expectLater(update(acquisitionCost: 2500000), throwsA(isA<StateError>()));
    await expectLater(update(residualValue: 250000), throwsA(isA<StateError>()));
    await expectLater(update(usefulLifeMonths: 60), throwsA(isA<StateError>()));

    final unchanged = (await repository.getAsset(id))!;
    expect(unchanged['acquisition_cost'], 2000000);
    expect(unchanged['residual_value'], 200000);
    expect(unchanged['useful_life_months'], 48);
    expect(await repository.getEvents(id), hasLength(1));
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

  test('cannot mark an asset disposed before a disposal accounting flow exists', () async {
    final repository = AssetInventoryRepository();
    final id = await repository.createAsset(
      name: 'Mesin Bor',
      category: 'Peralatan Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: 900000,
      usefulLifeMonths: 0,
    );

    await expectLater(
      repository.updateAsset(
        id: id,
        name: 'Mesin Bor',
        category: 'Peralatan Bengkel',
        quantity: 1,
        unit: 'unit',
        acquisitionCost: 900000,
        residualValue: 0,
        usefulLifeMonths: 0,
        conditionStatus: 'good',
        usageStatus: 'disposed',
      ),
      throwsA(isA<StateError>()),
    );

    final asset = (await repository.getAsset(id))!;
    expect(asset['usage_status'], 'available');
    expect(await repository.getNetBookValue(), 900000);
  });

  test('rejects partial maintenance payment until payable tracking is implemented', () async {
    final repository = AssetInventoryRepository();
    final db = await AppDatabase.instance.database;
    final id = await repository.createAsset(
      name: 'Kompresor Uji',
      category: 'Mesin Bengkel',
      quantity: 1,
      unit: 'unit',
      acquisitionCost: 1000000,
    );

    await expectLater(
      repository.addMaintenance(
        assetId: id,
        maintenanceType: 'Perbaikan',
        serviceDate: DateTime(2026, 12, 1),
        cost: 150000,
        cashPaidNow: 100000,
      ),
      throwsArgumentError,
    );
    await expectLater(
      repository.addMaintenance(
        assetId: id,
        maintenanceType: 'Perbaikan belum dibayar',
        serviceDate: DateTime(2026, 12, 1),
        cost: 150000,
        cashPaidNow: 0,
      ),
      throwsArgumentError,
    );
    expect(await repository.getMaintenance(id), isEmpty);
    expect(await db.query('cash_transactions'), isEmpty);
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
