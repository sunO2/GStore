import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/llm/local_llm_service.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File indexFile;
  final service = LocalLlmService.instance;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gstore_local_llm_test_');
    indexFile = File(p.join(tempDir.path, 'models.json'));
    service.debugResetForTest(dir: tempDir);
  });

  tearDown(() {
    service.debugResetForTest();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('LocalLlmService 模型索引保护', () {
    test('损坏的 models.json 读取失败后保留原文件，不被空索引覆盖', () async {
      const original = '{broken json';
      indexFile.writeAsStringSync(original);

      expect(await service.listModels(), isEmpty);

      expect(indexFile.existsSync(), isTrue);
      expect(indexFile.readAsStringSync(), original);
    });

    test('读取失败后 addModel/deleteModel 也不会覆盖原索引文件', () async {
      const original = 'not a json array';
      indexFile.writeAsStringSync(original);

      await service.addModel(
        id: 'new-model',
        name: 'New Model',
        url: 'https://example.com/new-model.gguf',
      );
      await service.deleteModel('new-model');

      expect(indexFile.readAsStringSync(), original);
    });

    test('顶层非数组 JSON 视为读取失败并保留原文件', () async {
      const original = '{"models": []}';
      indexFile.writeAsStringSync(original);

      expect(await service.listModels(), isEmpty);
      expect(indexFile.readAsStringSync(), original);
    });

    test('合法索引可加载，新增模型后原子写盘且无临时文件残留', () async {
      indexFile.writeAsStringSync(jsonEncode([
        {
          'id': 'existing',
          'name': 'Existing',
          'url': 'https://example.com/existing.gguf',
          'fileName': 'existing.gguf',
          'sizeBytes': 123,
          'quant': 'Q4_K_M',
          'paramsB': 3.0,
          'installedAt': 1000,
        }
      ]));

      final initial = await service.listModels();
      expect(initial.map((m) => m.id), <String>['existing']);

      await service.addModel(
        id: 'added',
        name: 'Added',
        url: 'https://example.com/added.gguf',
        fileName: 'added.gguf',
      );

      final decoded = jsonDecode(indexFile.readAsStringSync()) as List;
      expect(decoded, hasLength(2));
      expect(
        decoded.map((e) => (e as Map)['id']).toSet(),
        <String>{'existing', 'added'},
      );
      final leftovers = tempDir
          .listSync()
          .map((e) => p.basename(e.path))
          .where((name) => name.contains('.tmp.'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('deleteModel 删除不存在的模型不抛异常且不改索引文件', () async {
      final content = jsonEncode([
        {
          'id': 'existing',
          'name': 'Existing',
          'url': 'https://example.com/existing.gguf',
          'fileName': 'existing.gguf',
          'sizeBytes': 1,
          'quant': '',
          'paramsB': 0,
          'installedAt': 1,
        }
      ]);
      indexFile.writeAsStringSync(content);

      await service.deleteModel('missing');

      expect(indexFile.readAsStringSync(), content);
    });

    test('deleteModel 删除已有模型会移除模型文件并更新索引', () async {
      final modelDir = Directory(p.join(tempDir.path, 'existing'))
        ..createSync(recursive: true);
      final modelFile = File(p.join(modelDir.path, 'existing.gguf'))
        ..writeAsBytesSync([1, 2, 3]);
      indexFile.writeAsStringSync(jsonEncode([
        {
          'id': 'existing',
          'name': 'Existing',
          'url': 'https://example.com/existing.gguf',
          'fileName': 'existing.gguf',
          'sizeBytes': 3,
          'quant': '',
          'paramsB': 0,
          'installedAt': 1,
        }
      ]));

      await service.deleteModel('existing');

      expect(modelFile.existsSync(), isFalse);
      expect(jsonDecode(indexFile.readAsStringSync()), isEmpty);
    });
  });
}
