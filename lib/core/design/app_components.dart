/// Reusable UI components that follow the app design system
///
/// This library provides pre-built components that ensure consistency
/// across the application while reducing code duplication.
///
/// 组件按职责拆分到独立文件，本文件作为兼容 barrel 保持既有 import 路径
/// (`app_components.dart` / `design_tokens.dart`) 与全部公开符号不变。
library;

export 'app_button.dart';
export 'app_card.dart';
export 'app_editable_field.dart';
export 'app_editor_toolbar.dart';
export 'app_feedback.dart';
export 'app_icons.dart';
export 'app_loading.dart';
export 'app_segmented_controls.dart';
export 'app_selection.dart';
export 'app_text_field.dart';
