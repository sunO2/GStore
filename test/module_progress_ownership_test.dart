import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/rust/module_progress_ownership.dart';

void main() {
  final ownership = ModuleProgressOwnership.instance;

  setUp(ownership.debugReset);
  tearDown(ownership.debugReset);

  test('前台接管按引用计数抑制顶部横幅，结束后恢复', () {
    expect(ownership.isSuppressed('proxy'), isFalse);

    ownership.begin('proxy');
    expect(ownership.isSuppressed('proxy'), isTrue);
    expect(ownership.suppressed.value, contains('proxy'));

    ownership.begin('proxy');
    ownership.end('proxy');
    expect(ownership.isSuppressed('proxy'), isTrue, reason: '仍有另一个前台视图接管同一模块');

    ownership.end('proxy');
    expect(ownership.isSuppressed('proxy'), isFalse);
    expect(ownership.suppressed.value, isNot(contains('proxy')));
  });

  test('重复 end 不抛出且不会产生负数', () {
    ownership.end('proxy');
    ownership.end('proxy');
    expect(ownership.isSuppressed('proxy'), isFalse);
  });
}
