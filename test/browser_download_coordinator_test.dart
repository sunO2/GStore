import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/web/browser_download_coordinator.dart';

void main() {
  test('blob 分片缓冲由协调器托管并可随导航清理', () {
    final coordinator = BrowserDownloadCoordinator();
    final result = coordinator.addBlobChunk(
      id: 'blob-1',
      data: base64Encode(utf8.encode('hello')),
      index: 0,
      last: false,
      name: 'a.txt',
      mime: 'text/plain',
    );
    expect(result.completed, isFalse);
    expect(coordinator.activeBlobTransfers, 1);

    coordinator.clearBlobTransfers();
    expect(coordinator.activeBlobTransfers, 0);
  });
}
