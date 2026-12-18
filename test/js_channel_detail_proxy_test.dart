import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/model/proxy/JsChannelDetailProxy.dart';

void main() {
  test('description 为 appId 时回退到 des', () {
    final proxy = JsChannelDetailProxy({
      'appId': 'com.pingan.app',
      'description': 'com.pingan.app',
      'des': '图文详情内容',
    });

    expect(proxy.description, '图文详情内容');
  });

  test('正常 description 不被 des 覆盖', () {
    final proxy = JsChannelDetailProxy({
      'appId': 'com.pingan.app',
      'description': '正常描述',
      'des': '其他内容',
    });

    expect(proxy.description, '正常描述');
  });

  test('description 等于 packageName 且无有效 des → 返回空串（不回显包名）', () {
    final proxy = JsChannelDetailProxy({
      'appId': 'com.pingan.app',
      'packageName': 'com.pingan.app',
      'description': 'com.pingan.app',
    });

    expect(proxy.description, isEmpty);
  });

  test('description 等于 packageName 且 des 也无效 → 返回空串', () {
    final proxy = JsChannelDetailProxy({
      'appId': 'com.pingan.app',
      'packageName': 'com.pingan.app',
      'description': 'com.pingan.app',
      'des': 'com.pingan.app',
    });

    expect(proxy.description, isEmpty);
  });
}
