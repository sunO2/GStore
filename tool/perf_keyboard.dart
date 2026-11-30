// ignore_for_file: depend_on_referenced_packages
// Flutter 性能采样辅助脚本（工具，不参与 App 构建）。

import 'dart:async';
import 'dart:io';

import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

/// 对「点击地址栏标题 → 地址栏滑入 → 键盘弹出」这一段做帧级性能采样。
///
/// 用法：dart tool/perf_keyboard.dart <vm-service-ws-uri> [cycles] [serial]
///
/// 关键点：VM timeline 是环形缓冲（~32k 事件），WebView 一帧就会产生大量
/// Embedder/GL 事件，直接等 2.5s 再取会把 Frame 事件挤掉。所以这里在采样
/// 窗口内每 120ms 拉一次并去重合并。
const _defaultSerial = '99161FFAZ00AMH';
const _tapX = 300;
const _tapY = 2140;
const _windowMs = 2400;

Future<int> _adb(String serial, List<String> args) async {
  final result = await Process.run('adb', ['-s', serial, ...args]);
  if (result.exitCode != 0) {
    stderr.writeln('adb ${args.join(' ')} failed: ${result.stderr}');
  }
  return result.exitCode;
}

class _Span {
  _Span({
    required this.name,
    required this.cat,
    required this.tid,
    required this.ts,
    required this.dur,
    required this.args,
  });

  final String name;
  final String? cat;
  final int tid;
  final int ts;
  final int dur;
  final Map<String, dynamic>? args;
}

int? _i(Object? raw) => raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');

Map<String, dynamic>? _m(Object? raw) {
  if (raw is! Map) return null;
  return raw.map((k, v) => MapEntry(k.toString(), v));
}

String _ms(num micros) => (micros / 1000).toStringAsFixed(2);

class _Sample {
  _Sample(this.spans, this.threadNames, this.wallMs);

  final List<_Span> spans;
  final Map<int, String> threadNames;
  final int wallMs;

  int get uiTid => threadNames.entries
      .firstWhere((e) => e.value.startsWith('1.ui'),
          orElse: () => const MapEntry(-1, ''))
      .key;

  String threadOf(int? tid) {
    if (tid == null) return '?';
    final name = threadNames[tid];
    if (name == null) return 'tid=$tid';
    return name.split(' ').first;
  }

  List<_Span> get frames {
    final ui = uiTid;
    final marks = spans
        .where((s) =>
            s.tid == ui &&
            (s.name == 'Frame' || s.name == 'Animator::BeginFrame'))
        .toList()
      ..sort((a, b) => a.ts.compareTo(b.ts));
    final onlyFrame = marks.where((s) => s.name == 'Frame').toList();
    return onlyFrame.isNotEmpty ? onlyFrame : marks;
  }
}

void _printCycle(int index, _Sample sample) {
  final frames = sample.frames;
  stdout.writeln('\n===== cycle $index =====');
  stdout.writeln('wall=${sample.wallMs}ms spans=${sample.spans.length} '
      'frames=${frames.length} ui=${sample.threadOf(sample.uiTid)}');
  if (frames.length < 2) {
    stdout.writeln('(没有采样到帧)');
    return;
  }
  final origin = frames.first.ts;
  final intervals = <int>[];
  final durs = <int>[];
  for (var i = 0; i < frames.length; i++) {
    durs.add(frames[i].dur);
    if (i > 0) intervals.add(frames[i].ts - frames[i - 1].ts);
  }
  final sortedIntervals = [...intervals]..sort();
  final sortedDurs = [...durs]..sort();
  int pct(List<int> xs, double p) =>
      xs[(xs.length * p).floor().clamp(0, xs.length - 1)];
  stdout.writeln('frame dur: p50=${_ms(pct(sortedDurs, 0.5))} '
      'p90=${_ms(pct(sortedDurs, 0.9))} '
      'max=${_ms(sortedDurs.last)}');
  stdout.writeln('interval : p50=${_ms(pct(sortedIntervals, 0.5))} '
      'p90=${_ms(pct(sortedIntervals, 0.9))} '
      'max=${_ms(sortedIntervals.last)}');
  final jank125 = intervals.where((d) => d > 12500).length;
  final jank175 = intervals.where((d) => d > 17500).length;
  stdout.writeln('jank: >12.5ms $jank125/${intervals.length}, '
      '>17.5ms $jank175/${intervals.length}');

  // 每一帧该帧窗口内 UI/raster 的耗时。
  stdout.writeln('rel(ms)  ui_dur  gap  build  layout  paint  raster  atlas');
  for (var i = 0; i < frames.length; i++) {
    final f = frames[i];
    final next = i + 1 < frames.length ? frames[i + 1].ts : f.ts + 16700;
    double sumIn(int tid, Set<String> names) {
      var total = 0;
      for (final s in sample.spans) {
        if (s.tid != tid) continue;
        if (!names.contains(s.name)) continue;
        if (s.ts < f.ts || s.ts >= next) continue;
        total += s.dur;
      }
      return total / 1000;
    }

    final ui = sample.uiTid;
    final raster = sample.threadNames.entries
        .firstWhere((e) => e.value.startsWith('1.raster'),
            orElse: () => const MapEntry(-1, ''))
        .key;
    final gap = i == 0 ? 0 : f.ts - frames[i - 1].ts;
    final mark = gap > 12500 || f.dur > 12500 ? '  <--' : '';
    final rel = ((f.ts - origin) / 1000).toStringAsFixed(0).padRight(8);
    final dur = (f.dur / 1000).toStringAsFixed(2).padRight(9);
    final gapText = (gap / 1000).toStringAsFixed(2).padRight(7);
    final build = sumIn(ui, {'BUILD'}).toStringAsFixed(2).padRight(8);
    final layout =
        sumIn(ui, {'LAYOUT (root)', 'LAYOUT'}).toStringAsFixed(2).padRight(8);
    final paint =
        sumIn(ui, {'PAINT (root)', 'PAINT'}).toStringAsFixed(2).padRight(7);
    final rasterMs =
        sumIn(raster, {'Rasterizer::DoDraw'}).toStringAsFixed(2).padRight(8);
    final atlas = sumIn(raster, {'CreateGlyphAtlas'}).toStringAsFixed(2);
    stdout.writeln('+$rel$dur$gapText$build$layout$paint$rasterMs$atlas$mark');
  }

  final ranked = sample.spans.toList()..sort((a, b) => b.dur.compareTo(a.dur));
  stdout.writeln('-- slowest spans --');
  for (final s in ranked.take(12)) {
    stdout.writeln('+${((s.ts - origin) / 1000).toStringAsFixed(0)}ms  '
        '${_ms(s.dur)}ms  ${sample.threadOf(s.tid)}  '
        '[${s.cat ?? '-'}] ${s.name}');
  }
}

Future<_Sample> _measure(VmService service, String serial) async {
  final merged = <String, Map<String, dynamic>>{};
  final watch = Stopwatch()..start();
  while (watch.elapsedMilliseconds < _windowMs) {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final timeline = await service.getVMTimeline();
    for (final e in timeline.traceEvents ?? const <TimelineEvent>[]) {
      final json = e.json;
      if (json == null) continue;
      final key =
          '${json['ph']}|${json['tid']}|${json['ts']}|${json['name']}|${json['pid']}';
      merged[key] = json;
    }
  }
  final events = merged.values.toList();

  final threadNames = <int, String>{};
  for (final j in events) {
    if (j['ph'] == 'M' && j['name'] == 'thread_name') {
      final name = _m(j['args'])?['name']?.toString();
      final tid = _i(j['tid']);
      if (name != null && tid != null) threadNames[tid] = name;
    }
  }

  final ordered = events.where((j) => j['ph'] == 'B' || j['ph'] == 'E').toList()
    ..sort((a, b) => _i(a['ts'])!.compareTo(_i(b['ts'])!));
  final stack = <int, List<Map<String, dynamic>>>{};
  final spans = <_Span>[];
  for (final j in ordered) {
    final tid = _i(j['tid']) ?? 0;
    if (j['ph'] == 'B') {
      (stack[tid] ??= []).add(j);
      continue;
    }
    final frames = stack[tid];
    if (frames == null || frames.isEmpty) continue;
    final name = j['name']?.toString();
    var index = frames.length - 1;
    while (index >= 0 && frames[index]['name']?.toString() != name) {
      index--;
    }
    if (index < 0) continue;
    final begin = frames.removeAt(index);
    spans.add(_Span(
      name: name ?? '?',
      cat: begin['cat']?.toString(),
      tid: tid,
      ts: _i(begin['ts']) ?? 0,
      dur: (_i(j['ts']) ?? 0) - (_i(begin['ts']) ?? 0),
      args: _m(begin['args']),
    ));
  }
  return _Sample(spans, threadNames, watch.elapsedMilliseconds);
}

void main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
        'usage: dart tool/perf_keyboard.dart <ws-uri> [cycles] [serial]');
    exit(2);
  }
  final cycles = args.length > 1 ? int.tryParse(args[1]) ?? 1 : 1;
  final serial = args.length > 2 ? args[2] : _defaultSerial;
  final service = await vmServiceConnectUri(args.first);
  await service.setVMTimelineFlags(['Dart', 'Embedder', 'GC', 'Compiler']);

  stdout.writeln('display refresh: 90Hz (Pixel 4) — 每帧预算 11.1ms');
  for (var cycle = 1; cycle <= cycles; cycle++) {
    // 1) 点页面空白处关掉地址栏（地址栏遮罩 onTap），确认键盘已收起。
    await _adb(serial, ['shell', 'input', 'tap', '540', '800']);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    final ime = await Process.run(
        'adb', ['-s', serial, 'shell', 'dumpsys', 'input_method']);
    final shown = ime.stdout.toString().contains('mInputShown=true');
    if (shown) {
      stderr.writeln('[cycle $cycle] keyboard still shown, skip');
      continue;
    }

    // 2) 清空 timeline，点击底部标题胶囊。
    await service.clearVMTimeline();
    await _adb(serial, ['shell', 'input', 'tap', '$_tapX', '$_tapY']);
    final sample = await _measure(service, serial);
    _printCycle(cycle, sample);
  }

  await service.dispose();
}
