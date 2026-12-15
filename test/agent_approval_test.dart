import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_approval.dart';

void main() {
  group('AgentApprovalLedger.canonicalArgs', () {
    test('对象键顺序不影响规范化结果，嵌套对象递归排序', () {
      final a = <String, dynamic>{
        'b': 1,
        'a': <String, dynamic>{'z': 2, 'y': 3},
        'list': [3, 2, 1],
      };
      final b = <String, dynamic>{
        'list': [3, 2, 1],
        'a': <String, dynamic>{'y': 3, 'z': 2},
        'b': 1,
      };
      expect(AgentApprovalLedger.canonicalArgs(a),
          '{"a":{"y":3,"z":2},"b":1,"list":[3,2,1]}');
      expect(AgentApprovalLedger.argsHash(a), AgentApprovalLedger.argsHash(b));
    });

    test('数组顺序与参数值变化会改变哈希', () {
      final base = AgentApprovalLedger.argsHash({
        'action': 'uninstall',
        'packageName': 'com.example.app',
      });
      final reordered = AgentApprovalLedger.argsHash({
        'packageName': 'com.example.app',
        'action': 'uninstall',
      });
      final changed = AgentApprovalLedger.argsHash({
        'action': 'uninstall',
        'packageName': 'com.example.other',
      });
      final listChanged = AgentApprovalLedger.argsHash({
        'list': [1, 2],
      });
      final listChanged2 = AgentApprovalLedger.argsHash({
        'list': [2, 1],
      });
      expect(reordered, base);
      expect(changed, isNot(base));
      expect(listChanged2, isNot(listChanged));
    });
  });

  group('AgentApprovalLedger 一次性凭据', () {
    final args = <String, dynamic>{
      'action': 'uninstall',
      'packageName': 'com.example.app',
    };

    test('精确匹配 (toolName, argsHash, sessionId, turnId) 后一次性消费', () {
      final ledger = AgentApprovalLedger();
      ledger.issue(
        toolName: 'installedApps',
        args: args,
        sessionId: 's1',
        turnId: 't1',
      );

      // 任一维度不匹配都不消费、不批准。
      expect(
        ledger.consume(
          toolName: 'otherTool',
          args: args,
          sessionId: 's1',
          turnId: 't1',
        ),
        AgentApprovalResult.missing,
      );
      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: {'action': 'uninstall', 'packageName': 'com.example.evil'},
          sessionId: 's1',
          turnId: 't1',
        ),
        AgentApprovalResult.missing,
      );
      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: args,
          sessionId: 's2',
          turnId: 't1',
        ),
        AgentApprovalResult.missing,
      );
      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: args,
          sessionId: 's1',
          turnId: 't2',
        ),
        AgentApprovalResult.missing,
      );

      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: {'packageName': 'com.example.app', 'action': 'uninstall'},
          sessionId: 's1',
          turnId: 't1',
        ),
        AgentApprovalResult.approved,
      );
      // 第二次复用同一凭据必须拒绝。
      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: args,
          sessionId: 's1',
          turnId: 't1',
        ),
        AgentApprovalResult.missing,
      );
      expect(ledger.pendingCount, 0);
    });

    test('过期凭据 fail-closed', () {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      final ledger = AgentApprovalLedger(clock: () => now);
      ledger.issue(
        toolName: 'installedApps',
        args: args,
        sessionId: 's1',
        turnId: 't1',
        ttl: const Duration(seconds: 30),
      );
      now = now.add(const Duration(seconds: 31));
      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: args,
          sessionId: 's1',
          turnId: 't1',
        ),
        AgentApprovalResult.expired,
      );
      expect(ledger.pendingCount, 0);
    });

    test('clearForContext 只清理同 session/turn 的凭据', () {
      final ledger = AgentApprovalLedger();
      ledger.issue(
        toolName: 'installedApps',
        args: args,
        sessionId: 's1',
        turnId: 't1',
      );
      ledger.issue(
        toolName: 'installedApps',
        args: args,
        sessionId: 's1',
        turnId: 't2',
      );
      ledger.clearForContext(sessionId: 's1', turnId: 't1');
      expect(ledger.pendingCount, 1);
      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: args,
          sessionId: 's1',
          turnId: 't1',
        ),
        AgentApprovalResult.missing,
      );
      expect(
        ledger.consume(
          toolName: 'installedApps',
          args: args,
          sessionId: 's1',
          turnId: 't2',
        ),
        AgentApprovalResult.approved,
      );
    });
  });
}
