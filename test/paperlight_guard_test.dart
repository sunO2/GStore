import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Paperlight（轻纸）主题守卫测试（源码静态扫描）。
///
/// 与 `test/theme_tokens_test.dart`（令牌/主题构建断言）互补，重点守卫：
/// - SKILL 与规范源存在且包含关键规则标题
/// - 主题文档已对齐 Paperlight，不再保留旧弹层示例
/// - `lib/page/` 不再新增硬编码颜色 / 旧语义色 / 裸弹层 / 裸 loading
/// - 合理例外（二维码、品牌色、全屏预览遮罩等）以白名单 + 注释说明
/// - 主题设置页不再使用撞色 `Colors.grey / black / white`
/// - 设计系统预览页本身不硬编码颜色 / 字号
void main() {
  // 去掉注释，避免文档注释中的示例/说明触发误报（保留换行以维持行号）。
  String stripComments(String source) {
    final buffer = StringBuffer();
    var i = 0;
    var inLine = false;
    var inBlock = false;
    String? quote;

    while (i < source.length) {
      final ch = source[i];
      final next = i + 1 < source.length ? source[i + 1] : '';

      if (inLine) {
        if (ch == '\n') {
          inLine = false;
          buffer.write(ch);
        }
        i++;
        continue;
      }
      if (inBlock) {
        if (ch == '*' && next == '/') {
          inBlock = false;
          i += 2;
        } else {
          if (ch == '\n') buffer.write('\n');
          i++;
        }
        continue;
      }
      if (quote != null) {
        if (ch == '\\') {
          buffer.write(ch);
          if (next.isNotEmpty) buffer.write(next);
          i += 2;
          continue;
        }
        if (ch == quote) quote = null;
        buffer.write(ch);
        i++;
        continue;
      }
      if (ch == '/' && next == '/') {
        inLine = true;
        i += 2;
        continue;
      }
      if (ch == '/' && next == '*') {
        inBlock = true;
        i += 2;
        continue;
      }
      if (ch == "'" || ch == '"') {
        quote = ch;
        buffer.write(ch);
        i++;
        continue;
      }
      buffer.write(ch);
      i++;
    }
    return buffer.toString();
  }

  String normalize(String path) => path.replaceAll(r'\', '/');

  List<File> dartFiles(String root) {
    final dir = Directory(root);
    if (!dir.existsSync()) return const <File>[];
    return dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
  }

  /// 扫描 [root] 下全部 dart 文件，返回 `path:line: match` 形式的违规列表。
  List<String> scan(
    String root,
    RegExp pattern, {
    bool Function(String path, String match)? allow,
  }) {
    final violations = <String>[];
    for (final file in dartFiles(root)) {
      final path = normalize(file.path);
      final code = stripComments(file.readAsStringSync());
      for (final match in pattern.allMatches(code)) {
        final text = match.group(0) ?? '';
        if (allow != null && allow(path, text)) continue;
        final line = '\n'.allMatches(code.substring(0, match.start)).length + 1;
        violations.add('$path:$line: $text');
      }
    }
    return violations;
  }

  group('Paperlight 规范与文档守卫', () {
    test('SKILL 与规范源存在且包含关键规则标题', () {
      const skillPath = '.agents/skills/gstore-paperlight-theme/SKILL.md';
      final skill = File(skillPath);
      expect(skill.existsSync(), isTrue, reason: '$skillPath 应存在');
      final skillSource = skill.readAsStringSync();
      for (final heading in <String>[
        '## 禁止事项（硬性）',
        '### 颜色',
        '### 字体',
        '### 圆角',
        '### 间距',
        '## 组件配方',
        '## 开发检查清单',
      ]) {
        expect(
          skillSource.contains(heading),
          isTrue,
          reason: 'SKILL 缺少关键规则标题：$heading',
        );
      }
      for (final keyword in <String>[
        'AppDialogs',
        'AppLoading',
        'ColoredAliIcon',
        'AppMotion',
        'statusColors',
        'surfaceCanvas',
      ]) {
        expect(
          skillSource.contains(keyword),
          isTrue,
          reason: 'SKILL 应包含关键令牌/入口：$keyword',
        );
      }

      const specPath = 'docs/theme-language-design.md';
      final spec = File(specPath);
      expect(spec.existsSync(), isTrue, reason: '$specPath 应存在');
      final specSource = spec.readAsStringSync();
      for (final keyword in <String>[
        'Paperlight',
        '#2563EB',
        'surfaceCanvas',
        'GStoreStatusColors',
        'AppMotion',
        'AppSheetScaffold',
      ]) {
        expect(
          specSource.contains(keyword),
          isTrue,
          reason: '规范源应包含：$keyword',
        );
      }
    });

    test('主题文档已对齐 Paperlight 且无旧弹层示例残留', () {
      const docs = <String>[
        'theme.md',
        'theme-usage-guide.md',
        'docs/dynamic-color-spec.md',
      ];
      for (final path in docs) {
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: '$path 应存在');
        final source = file.readAsStringSync();
        expect(
          source.contains('Paperlight'),
          isTrue,
          reason: '$path 应注明 Paperlight',
        );
        expect(
          source.contains('2026-12-19'),
          isTrue,
          reason: '$path 应更新日期为 2026-12-19',
        );
        for (final legacy in <String>[
          'Get.snackbar(',
          'Get.bottomSheet(',
          'Get.defaultDialog(',
        ]) {
          expect(
            source.contains(legacy),
            isFalse,
            reason: '$path 不应保留过时示例：$legacy',
          );
        }
      }

      final theme = File('theme.md').readAsStringSync();
      for (final token in <String>[
        'surfaceCanvas',
        'surfaceCard',
        'surfaceRaised',
        'surfaceOverlay',
        'statusColors',
        'AppMotion',
        'AppDialogs',
        'AppSheet',
        'ColoredAliIcon',
        '#2563EB',
      ]) {
        expect(
          theme.contains(token),
          isTrue,
          reason: 'theme.md 应覆盖 Paperlight 令牌：$token',
        );
      }
      expect(
        theme.contains('使用 Dialog：'),
        isFalse,
        reason: '弹层规范不应再把 Dialog 作为主交互形态',
      );
    });
  });

  group('lib/page 弹层 / 加载 / 颜色守卫', () {
    test('禁止 Get.defaultDialog( / 手写 showModalBottomSheet( / 裸 AlertDialog(', () {
      final defaultDialog = scan('lib', RegExp(r'Get\.defaultDialog\s*\('));
      expect(defaultDialog, isEmpty, reason: '禁止 Get.defaultDialog：$defaultDialog');

      final getSheets = scan(
        'lib',
        RegExp(r'Get\.(snackbar|bottomSheet|showSnackbar)\s*\('),
      );
      expect(getSheets, isEmpty, reason: '禁止 GetX 弹层/提示：$getSheets');

      final modalSheets = scan(
        'lib',
        RegExp(r'showModalBottomSheet\s*(<[^>]*>)?\s*\('),
        allow: (path, _) => path.endsWith('lib/core/design/app_sheet.dart'),
      );
      expect(
        modalSheets,
        isEmpty,
        reason: 'showModalBottomSheet 仅允许统一骨架 app_sheet.dart：$modalSheets',
      );

      final alertDialogs = scan(
        'lib',
        RegExp(r'(?<![\w.])AlertDialog\s*\('),
      );
      expect(alertDialogs, isEmpty, reason: '禁止手写 AlertDialog：$alertDialogs');

      final dialogs = scan(
        'lib',
        RegExp(r'(?<![\w.])showDialog\s*(<[^>]*>)?\s*\('),
        // AppDialogs 内部实现（含兼容旧 API）是所有弹层的唯一呈现入口。
        allow: (path, _) => path.endsWith('lib/core/design/app_dialogs.dart'),
      );
      expect(
        dialogs,
        isEmpty,
        reason: '页面/业务代码禁止裸 showDialog，统一 AppDialogs / AppSheet：$dialogs',
      );
    });

    test('禁止裸 CircularProgressIndicator(，统一 AppLoading', () {
      final violations = scan(
        'lib',
        RegExp(r'CircularProgressIndicator\s*\('),
        allow: (path, _) => path.endsWith('lib/core/design/app_loading.dart'),
      );
      expect(
        violations,
        isEmpty,
        reason: 'CircularProgressIndicator 仅允许白名单 app_loading.dart：$violations',
      );
    });

    test('lib/page 的 Colors.* 仅限已注释的合理例外', () {
      // 合理例外白名单：仅允许列出的颜色令牌，文件内新增其他 Colors.xxx 也会失败。
      const allowedNamedColors = <String, Set<String>>{
        // 二维码必须白底黑码，不能跟随暗色主题。
        'lib/page/qr_tool/view.dart': <String>{'white'},
        'lib/page/web/web_tools_sheets.dart': <String>{'white'},
        // 搜索引擎品牌图标 + 品牌底上的白字。
        'lib/page/web/web_address_bar.dart': <String>{'white'},
        // 全屏图片预览固定深色遮罩 + 白色 loading/占位图标。
        'lib/page/agent/markdown_message.dart': <String>{
          'black87',
          'white',
          'white70',
        },
      };

      final violations = scan(
        'lib/page',
        RegExp(r'\bColors\.([A-Za-z0-9_]+)'),
        allow: (path, match) {
          if (match == 'Colors.transparent') return true;
          final token = match.substring('Colors.'.length);
          return allowedNamedColors[path]?.contains(token) ?? false;
        },
      );
      expect(
        violations,
        isEmpty,
        reason: '发现白名单外的 Colors.* 硬编码：$violations',
      );
    });

    test('lib/page 的 Color(0x...) 仅限白名单（品牌色 / 点阵 / 性能图表）', () {
      const whitelist = <String>{
        // About 品牌点阵矩阵装饰色。
        'lib/page/about/widgets/dot_matrix.dart',
        // 搜索引擎品牌色（Google/Bing/Baidu/DDG）。
        'lib/page/web/web_address_bar.dart',
        // 性能场景图表配色。
        'lib/page/perf/scene_perf_style.dart',
      };

      final violations = scan(
        'lib/page',
        RegExp(r'Color\s*\(\s*0x[0-9A-Fa-f]+\s*\)'),
        allow: (path, _) => whitelist.contains(path),
      );
      expect(
        violations,
        isEmpty,
        reason: '白名单外不应新增 Color(0x...) 硬编码：$violations',
      );
    });

    test('lib/page 不使用 AppColors 旧语义文字色 / 状态色 / 灰阶', () {
      final violations = scan(
        'lib/page',
        RegExp(
          r'\bAppColors\.('
          r'textPrimary|textSecondary|textTertiary|textDisabled|'
          r'success|successLight|successDark|'
          r'error|errorLight|errorDark|'
          r'warning|warningLight|warningDark|'
          r'info|infoLight|infoDark|'
          r'grey50|grey100|grey200|grey300|grey400|grey500|grey600|grey700|grey800|grey900'
          r')\b',
        ),
        // 白底二维码平板上的固定深色文字（保证夜间可扫码），已注释说明。
        allow: (path, match) =>
            path.endsWith('lib/page/detail/widgets.dart') &&
            match == 'AppColors.grey900',
      );
      expect(
        violations,
        isEmpty,
        reason: '页面应改用 colorScheme / theme.statusColors：$violations',
      );
    });
  });

  group('主题设置页与设计预览页守卫', () {
    test('theme_settings_page 不再使用撞色 Colors.grey / black / white', () {
      final file = File('lib/page/settings/theme_settings_page.dart');
      expect(file.existsSync(), isTrue);
      final source = stripComments(file.readAsStringSync());

      final collisions = RegExp(
        r'\bColors\.(grey\d*|black\d*|white\d*)\b',
      ).allMatches(source).map((m) => m.group(0)).toList();
      expect(
        collisions,
        isEmpty,
        reason: '主题设置页色卡/预览不应使用撞色灰黑白：$collisions',
      );

      // Paperlight 预设色板入口。
      expect(source.contains('AppColorPresets.values'), isTrue);
    });

    test('AppDesignPreviewPage 源码不硬编码颜色 / 字号且使用主题令牌', () {
      final file = File('lib/core/design/app_design_preview.dart');
      expect(file.existsSync(), isTrue, reason: '应存在设计系统预览页');
      final source = stripComments(file.readAsStringSync());

      expect(
        RegExp(r'\bColors\.').hasMatch(source),
        isFalse,
        reason: '预览页不应使用 Colors.*',
      );
      expect(
        RegExp(r'Color\s*\(\s*0x').hasMatch(source),
        isFalse,
        reason: '预览页不应使用 Color(0x...)',
      );
      expect(
        RegExp(r'\bfontSize\s*:').hasMatch(source),
        isFalse,
        reason: '预览页不应硬编码 fontSize',
      );
      expect(source.contains('Theme.of(context)'), isTrue);
      expect(source.contains('statusColors'), isTrue);
      expect(source.contains('surfaceCanvas'), isTrue);
    });
  });
}
