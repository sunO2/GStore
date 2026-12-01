import 'dart:math' as math;

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// 在页面里取站点主色。
///
/// 依次尝试：
/// 1. `meta[name=theme-color]`（含 `media` 深浅色两套）；
/// 2. 页面顶部真正看到的颜色（`elementFromPoint` 往上找背景色，不依赖 class 命名，
///    Vant / 自绘顶栏都能命中）；
/// 3. `header` / `nav` / `[role=banner]`；
/// 4. `body` 背景色。
///
/// 返回 `{"color":"...","source":"...","colors":[...]}` 的 JSON 字符串；
/// [colors] 是按优先级排好的候选色，由 Dart 侧挑第一个可用的（过滤白色/半透明）。
const String siteColorProbeScript = r"""
(function () {
  try {
    var out = { color: '', source: '', colors: [], href: location.href };
    var dark = false;
    try {
      dark = !!(window.matchMedia &&
        window.matchMedia('(prefers-color-scheme: dark)').matches);
    } catch (e) {}

    // 1) meta theme-color
    var metas = document.querySelectorAll('meta[name="theme-color"]');
    var lightColor = '';
    var darkColor = '';
    for (var i = 0; i < metas.length; i++) {
      var meta = metas[i];
      var value = (meta.getAttribute('content') || '').trim();
      if (!value) continue;
      var media = (meta.getAttribute('media') || '').toLowerCase();
      if (!media) {
        if (!lightColor) lightColor = value;
      } else if (media.indexOf('dark') >= 0) {
        if (!darkColor) darkColor = value;
      } else if (media.indexOf('light') >= 0) {
        if (!lightColor) lightColor = value;
      }
    }
    var metaColor = dark ? (darkColor || lightColor) : (lightColor || darkColor);
    if (metaColor) {
      out.color = metaColor;
      out.source = 'meta';
      out.colors = [metaColor];
      return JSON.stringify(out);
    }

    var vw = window.innerWidth || document.documentElement.clientWidth || 0;

    function pushColor(color, seen) {
      if (!color || color === 'transparent' || color === 'rgba(0, 0, 0, 0)') {
        return;
      }
      if (seen[color]) return;
      seen[color] = 1;
      out.colors.push(color);
    }

    // 顶栏经常用渐变（background-image）而不是纯色，取第一个色标。
    function pushGradient(image, seen) {
      if (!image || image === 'none') return;
      var match = image.match(/rgba?\([^)]*\)|#[0-9a-fA-F]{3,8}/);
      if (match) pushColor(match[0], seen);
    }

    // 2) 屏幕顶部实际渲染出来的那条色带
    var seen = {};
    var probeYs = [6, 20, 36, 56];
    for (var k = 0; k < probeYs.length; k++) {
      var hit = document.elementFromPoint(Math.floor(vw / 2), probeYs[k]);
      var guard = 0;
      while (hit && guard++ < 16) {
        var rect = hit.getBoundingClientRect();
        var style = window.getComputedStyle(hit);
        var bg = style.backgroundColor;
        var isSolid = bg && bg !== 'transparent' && bg !== 'rgba(0, 0, 0, 0)';
        var hasGradient = style.backgroundImage &&
          style.backgroundImage !== 'none';
        if (isSolid || hasGradient) {
          // 顶栏应该够宽，且不是整页大容器。
          if (rect.width >= vw * 0.5 && rect.height >= 8 && rect.height <= 240) {
            if (isSolid) {
              pushColor(bg, seen);
            }
            if (hasGradient) {
              pushGradient(style.backgroundImage, seen);
            }
          }
          break;
        }
        hit = hit.parentElement;
      }
    }

    // 3) header / nav / banner
    var semantics = [
      document.querySelector('header'),
      document.querySelector('nav'),
      document.querySelector('[role="banner"]')
    ];
    for (var j = 0; j < semantics.length; j++) {
      var el = semantics[j];
      if (!el) continue;
      var r = el.getBoundingClientRect();
      if (r.width < 200 || r.height < 24) continue;
      var style = window.getComputedStyle(el);
      pushColor(style.backgroundColor, seen);
      pushGradient(style.backgroundImage, seen);
    }

    // 4) body 背景
    var body = document.body || document.documentElement;
    if (body) {
      pushColor(window.getComputedStyle(body).backgroundColor, seen);
    }

    if (out.colors.length) {
      out.color = out.colors[0];
      out.source = 'page';
    }
    return JSON.stringify(out);
  } catch (e) {
    return '{"color":"","source":"","colors":[],"href":""}';
  }
})()
""";

/// 解析 CSS 颜色（`#rgb` / `#rgba` / `#rrggbb` / `#rrggbbaa` / `rgb()` / `rgba()` / `hsl()` / `hsla()`）。
///
/// 解析不了、或 `transparent` / `currentcolor` 之类的值返回 null。
Color? parseCssColor(String? raw) {
  final text = (raw ?? '').trim().toLowerCase();
  if (text.isEmpty || text == 'transparent' || text == 'none') return null;
  if (text == 'currentcolor' || text == 'inherit') return null;
  if (text.startsWith('#')) return _parseHex(text.substring(1));
  if (text.startsWith('rgb')) return _parseRgb(text);
  if (text.startsWith('hsl')) return _parseHsl(text);
  return null;
}

Color? _parseHex(String hex) {
  if (!RegExp(r'^[0-9a-f]+$').hasMatch(hex)) return null;
  int channel(int value) => math.min(255, math.max(0, value));
  switch (hex.length) {
    case 3:
    case 4:
      final r = int.parse(hex[0], radix: 16) * 17;
      final g = int.parse(hex[1], radix: 16) * 17;
      final b = int.parse(hex[2], radix: 16) * 17;
      final a = hex.length == 4 ? int.parse(hex[3], radix: 16) * 17 : 255;
      return Color.fromARGB(channel(a), channel(r), channel(g), channel(b));
    case 6:
    case 8:
      final r = int.parse(hex.substring(0, 2), radix: 16);
      final g = int.parse(hex.substring(2, 4), radix: 16);
      final b = int.parse(hex.substring(4, 6), radix: 16);
      final a =
          hex.length == 8 ? int.parse(hex.substring(6, 8), radix: 16) : 255;
      return Color.fromARGB(channel(a), channel(r), channel(g), channel(b));
    default:
      return null;
  }
}

/// `rgb(1, 2, 3)` / `rgba(1 2 3 / 50%)` 这类写法。
Color? _parseRgb(String raw) {
  final match = RegExp(r'^rgba?\(([^)]*)\)$').firstMatch(raw);
  if (match == null) return null;
  final parts = _splitArgs(match.group(1)!);
  if (parts.length < 3) return null;
  final r = _channel(parts[0]);
  final g = _channel(parts[1]);
  final b = _channel(parts[2]);
  if (r == null || g == null || b == null) return null;
  final alpha = parts.length > 3 ? _alpha(parts[3]) : 1.0;
  if (alpha == null) return null;
  return Color.fromARGB(
    (alpha * 255).round().clamp(0, 255),
    r,
    g,
    b,
  );
}

/// `hsl(210, 20%, 40%)` / `hsla(210deg 20% 40% / 0.5)`。
Color? _parseHsl(String raw) {
  final match = RegExp(r'^hsla?\(([^)]*)\)$').firstMatch(raw);
  if (match == null) return null;
  final parts = _splitArgs(match.group(1)!);
  if (parts.length < 3) return null;
  final hue = double.tryParse(
    parts[0].replaceAll('deg', '').replaceAll('turn', ''),
  );
  if (hue == null) return null;
  var degrees = hue;
  if (parts[0].endsWith('turn')) degrees = hue * 360;
  final saturation = _percent(parts[1]);
  final lightness = _percent(parts[2]);
  if (saturation == null || lightness == null) return null;
  final alpha = parts.length > 3 ? _alpha(parts[3]) : 1.0;
  if (alpha == null) return null;
  return HSLColor.fromAHSL(
    alpha,
    ((degrees % 360) + 360) % 360,
    saturation.clamp(0.0, 1.0),
    lightness.clamp(0.0, 1.0),
  ).toColor();
}

List<String> _splitArgs(String raw) => raw
    .split(RegExp(r'[,\s/]+'))
    .map((part) => part.trim())
    .where((part) => part.isNotEmpty)
    .toList();

int? _channel(String raw) {
  if (raw.endsWith('%')) {
    final value = double.tryParse(raw.substring(0, raw.length - 1));
    if (value == null) return null;
    return (value * 255 / 100).round().clamp(0, 255);
  }
  final value = double.tryParse(raw);
  if (value == null) return null;
  return value.round().clamp(0, 255);
}

double? _percent(String raw) {
  if (!raw.endsWith('%')) return null;
  final value = double.tryParse(raw.substring(0, raw.length - 1));
  if (value == null) return null;
  return (value / 100).clamp(0.0, 1.0);
}

double? _alpha(String raw) {
  if (raw.endsWith('%')) {
    final value = double.tryParse(raw.substring(0, raw.length - 1));
    if (value == null) return null;
    return (value / 100).clamp(0.0, 1.0);
  }
  final value = double.tryParse(raw);
  if (value == null) return null;
  return value.clamp(0.0, 1.0);
}

/// 这个颜色值不值得拿来给浏览器上色。
///
/// 半透明的（`rgba(0,0,0,0.3)` 之类）会透出页面内容，不能用；
/// header/body 取到的纯白、纯黑也视为「站点没有主色」，避免把白底站点染成灰。
bool isUsableSiteColor(Color color, {bool fromMeta = false}) {
  if (color.a < 0.6) return false;
  if (fromMeta) return true;
  final hsl = HSLColor.fromColor(color);
  if (hsl.saturation >= 0.06) return true;
  return hsl.lightness > 0.08 && hsl.lightness < 0.94;
}

/// 从取色脚本返回的 JSON 里挑第一个可用颜色。
///
/// 脚本会给一串候选（顶部色带 / header / body），这里按顺序过滤掉
/// 透明、纯白、纯黑之类的值；`meta theme-color` 声明的颜色直接采用。
Color? pickSiteColor(Object? payload) {
  if (payload is! Map) return null;
  final fromMeta = payload['source']?.toString() == 'meta';
  final colors = payload['colors'];
  final candidates = <Object?>[
    if (colors is List) ...colors,
    if (colors is! List || colors.isEmpty) payload['color'],
  ];
  for (final candidate in candidates) {
    final color = parseCssColor(candidate?.toString());
    if (color == null) continue;
    if (!isUsableSiteColor(color, fromMeta: fromMeta)) continue;
    return color;
  }
  return null;
}

/// WCAG AA 对正文的最小对比度。
const double kSiteBarMinContrast = 4.5;

/// 白字达到 AA 的最大相对亮度（≈0.183，此时黑白对比度相同）。
const double kSiteBarWhiteLuminanceLimit = 1.05 / kSiteBarMinContrast - 0.05;

/// 站点色是否「有彩度」。白/灰/黑这类中性色不需要压暗。
bool isVividSiteColor(Color color) =>
    HSLColor.fromColor(color).saturation >= 0.25;

/// 底栏 / 状态栏的最终底色。
///
/// - 很暗（白字本来就够）：原样；
/// - 浅色（正文用黑字）：原样；
/// - 中间调 + 有彩度（粉、橙、红这类）：压暗到白字刚好 4.5:1，走「品牌色 + 白字」，
///   比直接换黑字更接近浏览器工具栏的观感；
/// - 中间调 + 灰阶：原样，用黑字。
Color siteBarColor(Color site) {
  final luminance = site.computeLuminance();
  if (luminance <= kSiteBarWhiteLuminanceLimit) return site;
  if (luminance >= 0.5) return site;
  if (!isVividSiteColor(site)) return site;
  return _darkenUntilWhiteReadable(site);
}

/// 逐步混黑，直到白字对比度达标（保留色相，只压亮度）。
Color _darkenUntilWhiteReadable(Color color) {
  const black = Color(0xFF000000);
  var low = 0.0;
  var high = 0.75;
  for (var i = 0; i < 16; i++) {
    final mid = (low + high) / 2;
    final blended = Color.alphaBlend(black.withValues(alpha: mid), color);
    if (blended.computeLuminance() > kSiteBarWhiteLuminanceLimit) {
      low = mid;
    } else {
      high = mid;
    }
  }
  return Color.alphaBlend(black.withValues(alpha: high), color);
}

/// 站点色上的前景色（文字/图标）。
///
/// 规则：**白字优先，白字达不到 AA（4.5:1）时才用黑字**。
/// 判断依据是 WCAG 相对亮度而不是眼睛看到的明度：橙色、粉色看着「亮」，
/// 相对亮度只有 0.3 左右，白字只有 3:1——这类颜色由 [siteBarColor] 先压暗，
/// 压暗后这里会自然选中白字。
///
/// 任何底色都至少保证 4.5:1（黑白两档的交叉点在 L≈0.183，正好 4.58:1）。
Color siteBarForeground(Color barColor) {
  final luminance = barColor.computeLuminance();
  if (_contrastWithWhite(luminance) >= kSiteBarMinContrast) {
    return const Color(0xFFFFFFFF);
  }
  return const Color(0xFF000000);
}

/// 两个颜色的 WCAG 对比度。
double siteColorContrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// 标题胶囊色：在底色上偏移一点，且不牺牲和前景色的对比度。
Color siteBarCapsuleColor(Color bar, Color foreground) {
  const black = Color(0xFF000000);
  const white = Color(0xFFFFFFFF);
  final lighter = Color.alphaBlend(white.withValues(alpha: 0.12), bar);
  final darker = Color.alphaBlend(black.withValues(alpha: 0.12), bar);
  final lightOk = siteColorContrast(lighter, foreground) >= kSiteBarMinContrast;
  final darkOk = siteColorContrast(darker, foreground) >= kSiteBarMinContrast;
  if (lightOk && !darkOk) return lighter;
  if (darkOk && !lightOk) return darker;
  // 都可用时选和底色差别更明显的那个（纯白底就只能变暗）。
  return siteColorContrast(lighter, bar) >= siteColorContrast(darker, bar)
      ? lighter
      : darker;
}

double _contrastWithWhite(double luminance) => 1.05 / (luminance + 0.05);

/// 底色上该用深色还是浅色状态栏图标。
Brightness siteBarIconBrightness(Color barColor) =>
    siteBarForeground(barColor) == const Color(0xFFFFFFFF)
        ? Brightness.light
        : Brightness.dark;
