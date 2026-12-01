// ignore_for_file: depend_on_referenced_packages
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:digit_crud_bloc/models/global_search_params.dart';
import 'package:digit_crud_bloc/repositories/helpers/query_builder.dart';
import 'package:digit_crud_bloc/service/crud_service.dart';
import 'package:digit_crud_bloc/utils/utils.dart';
import 'package:digit_data_model/data_model.dart';
import 'package:digit_flow_builder/data/digit_crud_service.dart';
import 'package:digit_flow_builder/utils/scanner_comparison_utils.dart';
import 'package:digit_forms_engine/models/property_schema/property_schema.dart';
import 'package:digit_forms_engine/models/schema_object/schema_object.dart';
import 'package:digit_scanner/utils/scanned_stock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_campaign_field_worker_app/sampleJsonConfigs/manage_stock.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqlite3/open.dart' as sqlite;

/// Sierra Leone ITN, CR 3: on the stock Accept screen a bale or net code that
/// is already saved on any receipt on this phone is refused ("already
/// recorded"); a RETURNED receipt is not checked, since a returned bale was
/// legitimately received here before. The scanner hands the check
/// "00:<sscc>" / "01:…|21:<serial>"; receipts store "(00)…" / "(01)…(21)…"
/// under baleScannedStock<n>, piecesScannedStockManual<n>, …
class _FakeSearch extends CrudService {
  _FakeSearch(this.rows);

  final List<StockModel> rows;
  final queries = <GlobalSearchParameters>[];

  @override
  bool get isInitialized => true;

  /// Stands in for SQL `LIKE '%v%'` on the additional_fields JSON text (the
  /// real query is proven on SQLite below).
  @override
  Future<(Map<String, List<EntityModel>>, int)> searchEntities({
    required GlobalSearchParameters query,
  }) async {
    queries.add(query);
    final likes = query.filters
        .where((f) => f.field == 'additionalFields')
        .map((f) => f.value.toString().toLowerCase());
    final hits = rows
        .where((r) => likes.every((v) =>
            (r.additionalFields?.toJson() ?? '').toLowerCase().contains(v)))
        .toList();
    return ({'stock': hits}, hits.length);
  }
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

const bale = '00:176402178112799276';
const baleSaved = '(00)176402178112799276';
const netCamera = '01:07640217811612|11:31 Mar 2025|10:104925|21:32ABD3F11';
const netSavedCamera = '(01)07640217811612(11)250400(10)104925(21)32ABD3F11';
const netSavedManual = '(21)32abd3f11';

Map<String, dynamic>? findField(Object? node, String fieldName) {
  if (node is Map) {
    if (node['fieldName'] == fieldName) return node.cast<String, dynamic>();
    for (final value in node.values) {
      final found = findField(value, fieldName);
      if (found != null) return found;
    }
  } else if (node is List) {
    for (final value in node) {
      final found = findField(value, fieldName);
      if (found != null) return found;
    }
  }
  return null;
}

StockModel receipt(String id, Map<String, String> scans) => StockModel(
      clientReferenceId: id,
      tenantId: 'si',
      productVariantId: 'bednet',
      additionalFields: StockAdditionalFields(version: 1, fields: [
        const AdditionalField('stockEntryType', 'ISSUED'),
        const AdditionalField('status', 'ACCEPTED'),
        for (final e in scans.entries) AdditionalField(e.key, e.value),
      ]),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final dartNode = findField(sampleInventoryFlows, 'scannedStock')!;
  final schema = SchemaObject(name: 'RECEIPT', version: 1, pages: {
    'stockReceiptDetails': PropertySchema(
      type: PropertySchemaType.object,
      properties: {'scannedStock': PropertySchema.fromJson(dartNode)},
    ),
  });

  setUpAll(() {
    StockModelMapper.ensureInitialized();
    StockAdditionalFieldsMapper.ensureInitialized();
    AdditionalFieldMapper.ensureInitialized();
    AuditDetailsMapper.ensureInitialized();
    ClientAuditDetailsMapper.ensureInitialized();
  });

  test('the bundled JSON has the same scanner field as the Dart copy', () {
    final json = jsonDecode(
        File('assets/configs/json/INVENTORY.json').readAsStringSync());
    expect(jsonEncode(findField(json, 'scannedStock')), jsonEncode(dartNode));
    expect(dartNode['comparisonConfig'], isNotNull);
  });

  group('IDs', () {
    final scanRules = scanTypeRulesFrom((dartNode['validations'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((v) => v['type'] == 'scanTypes')['value']);
    test('a scan is identified by its rule AI only', () {
      const typed = ScannerComparisonUtils.scanTypeId;
      expect(typed(bale, scanRules), baleSaved);
      expect(typed(netCamera, scanRules), '(21)32abd3f11');
      expect(typed('21:32ABD3F11', scanRules), '(21)32abd3f11');
      expect(typed('01:07640217811612|10:104925', scanRules), isNull);
    });

    test('a saved code is read only from keys a rule owns', () {
      const stored = ScannerComparisonUtils.storedScanTypeId;
      expect(stored('baleScannedStock3', baleSaved, scanRules), baleSaved);
      expect(
          stored('baleScannedStockManual1', baleSaved, scanRules), baleSaved);
      expect(stored('piecesScannedStock12', netSavedCamera, scanRules),
          '(21)32abd3f11');
      expect(stored('piecesScannedStockManual1', netSavedManual, scanRules),
          '(21)32abd3f11');
      expect(stored('scanResource', baleSaved, scanRules), isNull);
      expect(stored('baleScannedStock1', netSavedCamera, scanRules), isNull);
      expect(stored('baleScannedStock1', null, scanRules), isNull);
    });
  });

  group('check on the Accept screen', () {
    Future<(bool, _FakeSearch)> check(
      String scanned,
      List<StockModel> rows, {
      String incoming = 'ISSUED',
    }) async {
      final crud = _FakeSearch(rows);
      CrudBlocSingleton().setData(
          crudService: crud,
          dynamicEntityModelListener: EntityModelMapMapper());
      final duplicate = await ScannerComparisonUtils.executeDuplicateCheck(
        schema,
        'RECEIPT',
        'scannedStock',
        scanned,
        const {},
        {'incomingStockEntryType': incoming, 'stockEntryType': 'RECEIPT'},
      );
      return (duplicate, crud);
    }

    test('a bale on an earlier receipt is refused, one LIKE query', () async {
      final (duplicate, crud) = await check(bale, [
        receipt('r1', {'baleScannedStock1': baleSaved})
      ]);
      expect(duplicate, isTrue);
      expect(crud.queries, hasLength(1));
      final filter = crud.queries.single.filters.single;
      expect([filter.field, filter.operator, filter.value, filter.root],
          ['additionalFields', 'containsAny', baleSaved, 'stock']);
    });

    test('a net scanned by camera matches its manual entry, and back',
        () async {
      expect(
          (await check(netCamera, [
            receipt('r1', {'piecesScannedStockManual1': netSavedManual})
          ]))
              .$1,
          isTrue);
      expect(
          (await check('21:32abd3f11', [
            receipt('r1', {'piecesScannedStock4': netSavedCamera})
          ]))
              .$1,
          isTrue);
    });

    test('a new code passes', () async {
      final (duplicate, _) = await check('00:176402178112799283', [
        receipt('r1', {'baleScannedStock1': baleSaved})
      ]);
      expect(duplicate, isFalse);
    });

    test('a longer serial that only starts with a saved one passes', () async {
      final (duplicate, crud) = await check('21:32ABD3F111', [
        receipt('r1', {'piecesScannedStockManual1': '(21)32ABD3F11'}),
        receipt('r2', {'piecesScannedStock1': '(21)32ABD3F1111'}),
      ]);
      expect(duplicate, isFalse);
      expect(crud.queries, hasLength(1));
    });

    test('the same text under a key no rule owns passes', () async {
      final (duplicate, _) = await check(bale, [
        receipt('r1', {'scanResource': baleSaved})
      ]);
      expect(duplicate, isFalse);
    });

    test('a RETURNED receipt is not checked at all', () async {
      final (duplicate, crud) = await check(
          bale,
          [
            receipt('r1', {'baleScannedStock1': baleSaved})
          ],
          incoming: 'RETURNED');
      expect(duplicate, isFalse);
      expect(crud.queries, isEmpty);
    });
  });

  /// flutter_tester has no SQLite of its own on Windows; Python's build has
  /// SQLITE_OMIT_AUTOINIT, so it is initialised once by hand. Null = no
  /// library found, the test is skipped.
  String? useHostSqlite() {
    if (Platform.isLinux) {
      sqlite.open.overrideForAll(() => DynamicLibrary.open('libsqlite3.so.0'));
      return 'libsqlite3.so.0';
    }
    if (!Platform.isWindows) return null;
    final dll = File('${Platform.environment['LOCALAPPDATA']}'
        r'\Programs\Python\Python312\DLLs\sqlite3.dll');
    if (!dll.existsSync()) return null;
    sqlite.open.overrideFor(sqlite.OperatingSystem.windows, () {
      final lib = DynamicLibrary.open(dll.path);
      lib.lookupFunction<Int32 Function(), int Function()>(
          'sqlite3_initialize')();
      return lib;
    });
    return dll.path;
  }

  final hostSqlite = useHostSqlite();

  test('on SQLite the LIKE finds 1 of 5,000 receipts, timed',
      skip: hostSqlite == null ? 'no host SQLite library' : false, () async {
    final directory = await Directory.systemTemp.createTemp('dup_scan_');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    final sql = LocalSqlDataStore();
    addTearDown(() async {
      await sql.close();
      PathProviderPlatform.instance = previousPaths;
      await directory.delete(recursive: true);
    });

    // 5,000 receipts with 10 bales + 10 nets each (100,000 codes).
    await sql.batch((b) => b.insertAll(sql.stock, [
          for (var i = 0; i < 5000; i++)
            receipt('r$i', {
              for (var n = 1; n <= 10; n++)
                'baleScannedStock$n':
                    '(00)1764021781${(i * 10 + n).toString().padLeft(8, '0')}',
              for (var n = 1; n <= 10; n++)
                'piecesScannedStock$n':
                    '(01)07640217811612(11)250400(10)104925(21)S$i-$n',
            }).companion,
        ]));

    Future<List<Map<String, dynamic>>> find(String id) =>
        QueryBuilder.queryRawTable(
          sql: sql,
          table: 'stock',
          select: const ['stock'],
          isPrimaryTable: true,
          // searchEntities always asks for the count too: a second LIKE scan.
          onCountFetched: (_) {},
          filters: [
            SearchFilter(
                field: 'additionalFields',
                operator: 'containsAny',
                value: id,
                root: 'stock'),
          ],
        );

    await find('(00)warm-up');
    final watch = Stopwatch()..start();
    final bales = await find('(00)176402178100012345');
    final nets = await find('(21)s4321-7');
    watch.stop();
    // ignore: avoid_print
    print(
        '2 scans (data + count each) over 5,000 receipts: ${watch.elapsedMilliseconds} ms');

    expect(bales.map((r) => r['client_reference_id']), ['r1234']);
    expect(nets.map((r) => r['client_reference_id']), ['r4321']);
  });
}
