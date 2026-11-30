import 'dart:math' as math;

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// 网站主题色的着色强度。
///
/// - [off] 不读站点色，底栏/状态栏保持主题色；
/// - [soft]（默认）把站点色淡染到主题色 surface 上，几乎不改变文字对比度；
/// - [strong]「沉浸」：保留站点色相，压低饱和度并把亮度对齐主题。
enum SiteColorStrength { off, soft, strong }

const Map<SiteColorStrength, String> kSiteColorStrengthLabels = {
  SiteColorStrength.off: '关闭',
  SiteColorStrength.soft: '淡染',
  SiteColorStrength.strong: '沉浸',
};

const Map<SiteColorStrength, String> kSiteColorStrengthHints = {
  SiteColorStrength.off: '底栏和状态栏只用应用主题色',
  SiteColorStrength.soft: '把网站主色很淡地混进底栏，文字对比度不变',
  SiteColorStrength.strong: '底栏改成网站主色的柔和版本',
};

/// 在页面里取站点主色：`meta[name=theme-color]` → header/nav → body 背景。
///
/// 返回 `{"color":"...","source":"meta|header|body"}` 的 JSON 字符串，
/// `color` 为空表示这个页面没有可用颜色。整段包在 try 里，页面异常也不影响浏览。
const String siteColorProbeScript = r'''
(function () {
  try {
    var out = { color: '', source: '' };
    var dark = false;
    try {
      dark = !!(window.matchMedia &&
        window.matchMedia('(prefers-color-scheme: dark)').matches);
    } catch (e) {}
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
      return JSON.stringify(out);
    }
    var candidates = [
      document.querySelector('header'),
      document.querySelector('nav'),
      document.querySelector('[role="banner"]')
    ];
    for (var j = 0; j < candidates.length; j++) {
      var el = candidates[j];
      if (!el) continue;
      var rect = el.getBoundingClientRect();
      if (rect.width < 200 || rect.height < 24) continue;
      var bg = window.getComputedStyle(el).backgroundColor;
      if (!bg || bg === 'transparent' || bg === 'rgba(0, 0, 0, 0)') continue;
      out.color = bg;
      out.source = 'header';
      return JSON.stringify(out);
    }
    var body = document.body || document.documentElement;
    var bodyBg = body ? window.getComputedStyle(body).backgroundColor : '';
    if (bodyBg && bodyBg !== 'transparent' &&
        bodyBg !== 'rgba(0, 0, 0, 0)') {
      out.color = bodyBg;
      out.source = 'body';
    }
    return JSON.stringify(out);
  } catch (e) {
    return '{"color":"","source":""}';
  }
})()
''';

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

/// 站点主色 → 底栏 / 状态栏的底色（与当前主题兼容，文字仍用主题 token）。
Color resolveSiteBarColor({
  required Color site,
  required ColorScheme scheme,
  required SiteColorStrength strength,
}) {
  final base = scheme.surface;
  switch (strength) {
    case SiteColorStrength.off:
      return base;
    case SiteColorStrength.soft:
      return Color.alphaBlend(site.withValues(alpha: 0.14), base);
    case SiteColorStrength.strong:
      final hsl = HSLColor.fromColor(site);
      // 站点色本身是灰阶（黑白灰）时不硬套色相，退化成淡染。
      if (hsl.saturation < 0.06) {
        return Color.alphaBlend(site.withValues(alpha: 0.18), base);
      }
      final dark = scheme.brightness == Brightness.dark;
      return HSLColor.fromAHSL(
        1,
        hsl.hue,
        (hsl.saturation * 0.8).clamp(0.25, 0.55),
        dark ? 0.2 : 0.88,
      ).toColor();
  }
}

/// 底色上该用深色还是浅色状态栏图标。
Brightness siteBarIconBrightness(Color barColor) =>
    ThemeData.estimateBrightnessForColor(barColor) == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
