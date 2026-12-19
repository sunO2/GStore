/// 「请求调试」环境分区（plan todo 34）：环境列表 + 键值对编辑 + 当前环境切换。
///
/// 独立文件，便于工作台壳 [RequestDebugPage] 只做最小接线；环境 CRUD 走
/// [RequestDebugStore]（纯内存，随后经 [RequestDebugFacade.save] 落盘）。
///
/// 能力：
/// - 环境列表：名称 + 变量数 + 当前环境标记；
/// - 当前环境切换：点左侧图标设为 / 取消当前环境（`{{var}}` 替换据此取值）；
/// - 键值对编辑：统一底部弹层（名称 + 动态 key/value 行）；
/// - 新建 / 编辑 / 删除（删除经危险二次确认）。
///
/// 设计约束：颜色 / 字号全取主题令牌（[Theme.of]），弹层走统一底部弹层
/// （[AppSheet] / [AppDialogs]），零硬编码颜色 / 字号。
library;

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_sheet.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/request_debug/request_debug.dart';

import 'import_export_actions.dart';
import 'search_sort_bar.dart';

// ==================== 分区组件 ====================

/// 环境分区：环境列表 + 当前环境切换 + 键值对编辑。
class RequestDebugEnvironmentSection extends StatefulWidget {
  const RequestDebugEnvironmentSection({
    super.key,
    required this.facade,
    this.saveFile,
  });

  /// 窄门面（store CRUD + 落盘）。
  final RequestDebugFacade facade;

  /// 导出文件保存接缝（测试注入；为空时走 [FilePicker]）。
  final DebugSaveFile? saveFile;

  @override
  State<RequestDebugEnvironmentSection> createState() =>
      _RequestDebugEnvironmentSectionState();
}

class _RequestDebugEnvironmentSectionState
    extends State<RequestDebugEnvironmentSection> {
  RequestDebugFacade get _facade => widget.facade;

  /// 搜索查询串（空 = 不过滤）。
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  /// 排序顺序（默认原序）。
  DebugSortOrder _sort = DebugSortOrder.original;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  // ==================== 动作 ====================

  /// 打开编辑器（[environment] 为 `null` 表示新建）。
  Future<void> _openEditor(DebugEnvironment? environment) async {
    final result = await AppSheet.showCustom<DebugEnvironment>(
      context: context,
      builder: (_) => _EnvironmentEditorSheet(environment: environment),
    );
    if (result == null || !mounted) return;
    if (environment == null) {
      _facade.store.addEnvironment(
        name: result.name,
        vars: result.vars,
        secretVars: result.secretVars,
      );
    } else {
      _facade.store.updateEnvironment(result);
    }
    final ok = await _persist();
    if (!mounted || !ok) return;
    AppDialogs.showSuccess(environment == null ? '环境已创建' : '环境已保存');
  }

  /// 复制环境：沿用 [RequestDebugStore.addEnvironment] 生成新 id，复制名称
  /// （追加唯一「副本」后缀）、全部变量与密钥标记，并落盘。
  Future<void> _duplicateEnvironment(DebugEnvironment environment) async {
    final store = _facade.store;
    final existingNames = store.environments.map((e) => e.name).toSet();
    var copyName = '${environment.name} 副本';
    var suffix = 2;
    while (existingNames.contains(copyName)) {
      copyName = '${environment.name} 副本 $suffix';
      suffix++;
    }
    store.addEnvironment(
      name: copyName,
      vars: Map<String, String>.of(environment.vars),
      secretVars: Set<String>.of(environment.secretVars),
    );
    final ok = await _persist();
    if (!mounted || !ok) return;
    AppDialogs.showSuccess('环境已复制');
  }

  Future<void> _delete(DebugEnvironment environment) async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '删除环境',
      message: '将删除环境「${environment.name}」及其全部变量，此操作无法撤销。',
      confirmText: '删除',
      isDangerous: true,
    );
    if (ok != true || !mounted) return;
    _facade.store.removeEnvironment(environment.id);
    await _persist();
  }

  /// 当前环境切换：点已激活项则取消激活。
  Future<void> _toggleActive(DebugEnvironment environment) async {
    final isActive = _facade.store.activeEnvironmentId == environment.id;
    _facade.store.setActiveEnvironment(isActive ? null : environment.id);
    await _persist();
  }

  Future<bool> _persist() async {
    final ok = await _facade.save();
    if (!mounted) return ok;
    if (!ok) {
      AppDialogs.showError('保存失败，改动未写入磁盘');
    }
    setState(() {});
    return ok;
  }

  /// 把当前环境导出为 JSON 文件。
  Future<void> _exportEnvironments() => exportDebugEnvironments(
    context,
    _facade.store.environments,
    saveFile: widget.saveFile,
  );

  // ==================== 构建 ====================

  @override
  Widget build(BuildContext context) {
    final store = _facade.store;
    // 过滤 + 排序为纯函数，不改动 store 的 CRUD 语义。
    final displayed = sortDebugEnvironments(
      filterDebugEnvironments(store.environments, _query),
      _sort,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(context),
        const Divider(height: 1),
        Expanded(
          child: store.environments.isEmpty
              ? _buildEmpty(context)
              : displayed.isEmpty
              ? _buildSearchEmpty(context)
              : ListView.builder(
                  padding: AppSpacing.onlyVerticalSM,
                  itemCount: displayed.length,
                  itemBuilder: (context, index) =>
                      _buildEnvironment(context, displayed[index]),
                ),
        ),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final active = _facade.store.activeEnvironment;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.sm,
            AppSpacing.sm,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('环境', style: theme.textTheme.titleMedium),
                    Text(
                      '当前：${active?.name ?? '未设置'}',
                      key: const Key('request-debug-environment-current'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('request-debug-environment-export'),
                tooltip: '导出环境 JSON',
                icon: const Icon(TablerIcons.file_download),
                onPressed: _exportEnvironments,
              ),
              IconButton(
                key: const Key('request-debug-environment-add'),
                tooltip: '新建环境',
                icon: const Icon(TablerIcons.plus),
                onPressed: () => _openEditor(null),
              ),
            ],
          ),
        ),
        DebugSearchSortBar(
          sectionId: 'request-debug-environment',
          hint: '搜索环境 / 变量',
          controller: _searchCtrl,
          query: _query,
          sort: _sort,
          onQueryChanged: (value) => setState(() => _query = value),
          onSortChanged: (value) => setState(() => _sort = value),
        ),
      ],
    );
  }

  Widget _buildEnvironment(BuildContext context, DebugEnvironment environment) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isActive = _facade.store.activeEnvironmentId == environment.id;
    final foreground = AppSelectionStyle.foregroundColor(
      context,
      selected: isActive,
      fallback: scheme.onSurface,
    );
    return AppSelectionStyle.wrapRow(
      context: context,
      selected: isActive,
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          key: Key('request-debug-environment-${environment.id}'),
          selected: isActive,
          leading: IconButton(
            key: Key('request-debug-environment-active-${environment.id}'),
            tooltip: isActive ? '取消当前环境' : '设为当前环境',
            icon: Icon(
              isActive ? TablerIcons.circle_dot : TablerIcons.circle,
              color: isActive ? scheme.primary : scheme.onSurfaceVariant,
            ),
            onPressed: () => _toggleActive(environment),
          ),
          title: Text(
            environment.name,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: foreground,
              fontWeight: isActive
                  ? AppTypography.weightSemiBold
                  : AppTypography.weightRegular,
            ),
          ),
          subtitle: Text(
            '${environment.vars.length} 个变量${isActive ? ' · 当前环境' : ''}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: isActive ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          onTap: () => _openEditor(environment),
          trailing: PopupMenuButton<String>(
            key: Key('request-debug-environment-menu-${environment.id}'),
            icon: const Icon(TablerIcons.dots),
            onSelected: (value) {
              switch (value) {
                case 'edit':
                  _openEditor(environment);
                case 'duplicate':
                  _duplicateEnvironment(environment);
                case 'delete':
                  _delete(environment);
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem<String>(
                key: Key('request-debug-environment-edit-${environment.id}'),
                value: 'edit',
                child: const Text('编辑'),
              ),
              PopupMenuItem<String>(
                key: Key('request-debug-environment-duplicate-${environment.id}'),
                value: 'duplicate',
                child: const Text('复制环境'),
              ),
              PopupMenuItem<String>(
                key: Key('request-debug-environment-delete-${environment.id}'),
                value: 'delete',
                child: const Text('删除'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchEmpty(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      key: const Key('request-debug-environment-search-empty'),
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              TablerIcons.search_off,
              size: AppTypography.iconXXXL,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('未找到匹配的环境', style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '试试其他关键字，或清空搜索查看全部。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ColoredAliIcon(
              icon: TablerIcons.variable,
              size: AppTypography.iconXXXL,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('暂无环境', style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '创建环境后可集中管理 {{变量}} 并一键切换。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ==================== 环境编辑器 ====================

/// 环境编辑器弹层：名称 + 动态键值对。
class _EnvironmentEditorSheet extends StatefulWidget {
  const _EnvironmentEditorSheet({required this.environment});

  /// 待编辑环境；`null` = 新建。
  final DebugEnvironment? environment;

  @override
  State<_EnvironmentEditorSheet> createState() =>
      _EnvironmentEditorSheetState();
}

class _EnvironmentEditorSheetState extends State<_EnvironmentEditorSheet> {
  late final TextEditingController _name;
  final List<_EnvVarRow> _rows = <_EnvVarRow>[];

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.environment?.name ?? '');
    final vars = widget.environment?.vars ?? const <String, String>{};
    final secretVars = widget.environment?.secretVars ?? const <String>{};
    for (final entry in vars.entries) {
      _rows.add(
        _EnvVarRow(
          key: entry.key,
          value: entry.value,
          secret: secretVars.contains(entry.key),
        ),
      );
    }
    if (_rows.isEmpty) _rows.add(_EnvVarRow());
  }

  @override
  void dispose() {
    _name.dispose();
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  void _addRow() => setState(() => _rows.add(_EnvVarRow()));

  void _removeRow(int index) {
    setState(() {
      _rows.removeAt(index).dispose();
      if (_rows.isEmpty) _rows.add(_EnvVarRow());
    });
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      AppDialogs.showError('环境名称不能为空');
      return;
    }
    final vars = <String, String>{};
    final secretVars = <String>{};
    for (final row in _rows) {
      final key = row.key.text.trim();
      if (key.isEmpty) continue;
      vars[key] = row.value.text;
      if (row.secret) secretVars.add(key);
    }
    Navigator.of(context).pop(
      DebugEnvironment(
        id: widget.environment?.id ?? '',
        name: name,
        vars: vars,
        secretVars: secretVars,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppSheetScaffold(
      title: widget.environment == null ? '新建环境' : '编辑环境',
      subtitle: '键值对供 {{变量}} 替换使用',
      icon: const ColoredAliIcon(icon: TablerIcons.variable),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('request-debug-env-name'),
            controller: _name,
            decoration: const InputDecoration(
              labelText: '环境名称',
              hintText: 'dev / staging / prod …',
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(child: Text('变量', style: theme.textTheme.titleSmall)),
              TextButton.icon(
                key: const Key('request-debug-env-var-add'),
                onPressed: _addRow,
                icon: const Icon(TablerIcons.plus, size: AppTypography.iconSM),
                label: const Text('添加变量'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _buildVarRows(context),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('request-debug-env-save'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }

  /// 变量行区：≥2 行时可拖拽重排（仅移动行对象，**绝不 dispose 控制器**，
  /// 避免拖拽后编辑触发 disposed-controller 异常）。
  Widget _buildVarRows(BuildContext context) {
    if (_rows.length < 2) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < _rows.length; i++) _buildVarRow(context, i),
        ],
      );
    }
    return ReorderableListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      onReorderItem: (oldIndex, newIndex) {
        setState(() {
          // `onReorderItem` 已为「移除 oldIndex」调整 newIndex。
          final row = _rows.removeAt(oldIndex);
          _rows.insert(newIndex, row);
        });
      },
      children: [
        for (var i = 0; i < _rows.length; i++)
          _buildVarRow(context, i, key: ObjectKey(_rows[i])),
      ],
    );
  }

  Widget _buildVarRow(BuildContext context, int index, {Key? key}) {
    final row = _rows[index];
    return Padding(
      key: key,
      padding: AppSpacing.onlyBottomSM,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 窄屏下键 / 值 / 操作按钮改为上下两行，避免挤压溢出。
          final compact = constraints.maxWidth < 420;
          final dragHandle = _rows.length >= 2
              ? SizedBox(
                  width: 40,
                  height: 40,
                  child: Listener(
                    key: Key('request-debug-env-drag-$index'),
                    onPointerDown: (_) =>
                        FocusManager.instance.primaryFocus?.unfocus(),
                    child: ReorderableDragStartListener(
                      index: index,
                      child: const Icon(TablerIcons.grip_vertical),
                    ),
                  ),
                )
              : null;
          final keyField = TextField(
            key: Key('request-debug-env-key-$index'),
            controller: row.key,
            decoration: const InputDecoration(
              labelText: '键',
            ),
          );
          final valueField = TextField(
            key: Key('request-debug-env-value-$index'),
            controller: row.value,
            decoration: const InputDecoration(
              labelText: '值',
            ),
          );
          final secretButton = IconButton(
            key: Key('request-debug-env-secret-$index'),
            tooltip: row.secret ? '取消密钥标记' : '标记为密钥（加密存储）',
            icon: Icon(row.secret ? TablerIcons.lock : TablerIcons.lock_open),
            color: row.secret ? Theme.of(context).colorScheme.primary : null,
            onPressed: () => setState(() => row.secret = !row.secret),
          );
          final removeButton = IconButton(
            key: Key('request-debug-env-remove-$index'),
            tooltip: '删除变量',
            icon: const Icon(TablerIcons.trash),
            onPressed: () => _removeRow(index),
          );

          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    // 显式拖拽手柄：buildDefaultDragHandles:false 下唯一拖拽入口；
                    // 按下即先移除焦点，规避聚焦 TextField 参与拖拽时的 LeaderLayer 断言。
                    if (dragHandle != null) dragHandle,
                    Expanded(child: keyField),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    Expanded(child: valueField),
                    secretButton,
                    removeButton,
                  ],
                ),
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 显式拖拽手柄：buildDefaultDragHandles:false 下唯一拖拽入口；
              // 按下即先移除焦点，规避聚焦 TextField 参与拖拽时的 LeaderLayer 断言。
              if (dragHandle != null) dragHandle,
              Expanded(child: keyField),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: valueField),
              secretButton,
              removeButton,
            ],
          );
        },
      ),
    );
  }
}

/// 环境变量行（一对 key/value 控制器 + 是否密钥标记）。
class _EnvVarRow {
  _EnvVarRow({String key = '', String value = '', this.secret = false})
    : key = TextEditingController(text: key),
      value = TextEditingController(text: value);

  final TextEditingController key;
  final TextEditingController value;

  /// 是否标记为密钥（值走安全存储，见 todo 9）。
  bool secret;

  void dispose() {
    key.dispose();
    value.dispose();
  }
}
