import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/page/agent/chat_list_view.dart';

/// WS-J UI 规范回归测试：
/// - 渠道历史构建/版本选择弹层迁移到统一 AppSheetScaffold
/// - 指定页面无残留 CircularProgressIndicator
/// - 指定页面硬编码颜色清理（工具色跟随主题令牌；预览遮罩固定色带注释保留）
void main() {
  String read(String path) => File(path).readAsStringSync();

  const targetFiles = <String>[
    'lib/core/design/channel_build_history_sheet.dart',
    'lib/core/design/channel_version_picker_sheet.dart',
    'lib/page/app_snapshot/view.dart',
    'lib/page/app_snapshot/apps_list.dart',
    'lib/page/local_llm/view.dart',
    'lib/page/fdroid_repo/mirror_dialog.dart',
    'lib/page/fdroid_repo/logic.dart',
    'lib/page/apk_browser/directory_view.dart',
    'lib/page/detail/view.dart',
    'lib/page/agent/markdown_message.dart',
    'lib/page/agent/chat_list_view.dart',
  ];

  group('WS-J 弹层规范守卫', () {
    test('channel sheets 不再裸用 showModalBottomSheet，统一 AppSheet.showCustom + AppSheetScaffold',
        () {
      for (final path in const [
        'lib/core/design/channel_build_history_sheet.dart',
        'lib/core/design/channel_version_picker_sheet.dart',
      ]) {
        final source = read(path);
        expect(
          RegExp(r'\bshowModalBottomSheet\s*\(').hasMatch(source),
          isFalse,
          reason: '$path 不得再直接调用 showModalBottomSheet',
        );
        expect(source.contains('AppSheet.showCustom'), isTrue, reason: path);
        expect(source.contains('AppSheetScaffold'), isTrue, reason: path);
      }
    });
  });

  group('WS-J loading 规范守卫', () {
    test('指定页面无残留 CircularProgressIndicator', () {
      for (final path in targetFiles) {
        final source = read(path);
        expect(
          source.contains('CircularProgressIndicator'),
          isFalse,
          reason: '$path 应统一使用 AppLoading',
        );
      }
    });
  });

  group('WS-J 颜色规范守卫', () {
    test('agent/chat_list_view.dart 工具色/状态色全部走 ColorScheme', () {
      final source = read('lib/page/agent/chat_list_view.dart');
      expect(RegExp(r'\bColors\.').hasMatch(source), isFalse);
      expect(RegExp(r'\bColor\(0x').hasMatch(source), isFalse);
      expect(RegExp(r'\bAppColors\.').hasMatch(source), isFalse);
    });

    test('其余指定页面无硬编码状态/文本色（透明/遮罩例外需注释）', () {
      for (final path in const [
        'lib/page/app_snapshot/view.dart',
        'lib/page/app_snapshot/apps_list.dart',
        'lib/page/local_llm/view.dart',
        'lib/page/fdroid_repo/mirror_dialog.dart',
        'lib/page/fdroid_repo/logic.dart',
        'lib/page/apk_browser/directory_view.dart',
      ]) {
        final source = read(path);
        expect(RegExp(r'\bColors\.').hasMatch(source), isFalse, reason: path);
        expect(RegExp(r'\bColor\(0x').hasMatch(source), isFalse, reason: path);
        expect(RegExp(r'\bAppColors\.').hasMatch(source), isFalse, reason: path);
      }

      final detail = read('lib/page/detail/view.dart');
      expect(RegExp(r'\bColors\.').hasMatch(detail), isFalse);
      expect(RegExp(r'\bColor\(0x').hasMatch(detail), isFalse);
      expect(detail.contains('AppColors.textPrimary'), isFalse);
      // 详情页仅保留透明度常量（非颜色语义）。
      expect(RegExp(r'AppColors\.(?!alpha)').hasMatch(detail), isFalse);

      final markdown = read('lib/page/agent/markdown_message.dart');
      expect(markdown.contains('CircularProgressIndicator'), isFalse);
      expect(RegExp(r'\bAppColors\.').hasMatch(markdown), isFalse);
      // 全屏图片预览的黑色遮罩/白色图标是明确的视觉例外，需带注释保留。
      expect(
        RegExp(r'Colors\.(?!black87|white\b|white70|transparent)')
            .hasMatch(markdown),
        isFalse,
      );
      expect(markdown.contains('showFullscreenPreview'), isTrue);
    });
  });

  group('WS-J Agent 工具色跟随主题', () {
    Future<TextStyle?> pumpToolChip(
      WidgetTester tester,
      ColorScheme scheme,
    ) async {
      final messages = ValueNotifier<List<AgentMessage>>([
        AgentMessage(
          isUser: false,
          isToolResult: true,
          text: '',
          toolName: 'webView',
          toolType: AgentToolType.webView,
          toolStatus: AgentToolStatus.done,
          toolDetail: 'ok',
          turnId: 't1',
        ),
      ]);
      final scroll = ScrollController();
      addTearDown(messages.dispose);
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme, useMaterial3: true),
          home: Scaffold(
            body: AgentChatListView(
              messages: messages,
              scrollController: scroll,
              isGenerating: false,
              hasMoreHistory: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<Text>(find.text('网页调试')).style;
    }

    testWidgets('工具胶囊颜色使用当前 ColorScheme 语义角色而非固定 Colors.*',
        (tester) async {
      final light = ColorScheme.fromSeed(
        seedColor: Colors.deepPurple,
        brightness: Brightness.light,
      );
      final lightStyle = await pumpToolChip(tester, light);
      expect(lightStyle?.color, light.primary);

      final dark = ColorScheme.fromSeed(
        seedColor: Colors.green,
        brightness: Brightness.dark,
      );
      final darkStyle = await pumpToolChip(tester, dark);
      expect(darkStyle?.color, dark.primary);
      expect(darkStyle?.color, isNot(lightStyle?.color));
    });
  });
}
