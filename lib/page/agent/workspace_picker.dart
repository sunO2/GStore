import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

/// 弹出工作区选择器（新建应用内工作区 / 选择 SAF 目录）。
///
/// 只负责选择/创建，不负责绑定当前会话；调用方拿到结果后执行
/// [AgentService.setWorkspaceForCurrentSession]。
Future<AgentWorkspaceInfo?> showAgentWorkspacePicker(
  BuildContext context,
  AgentService service,
) async {
  final workspaces = await service.workspaceService.workspaces();
  final current = await service.workspaceService.currentWorkspace();
  if (!context.mounted) return null;

  final selected = await AppSheet.show<String>(
    context: context,
    title: '选择工作区',
    content: Builder(
      builder: (sheetContext) {
        final ThemeData theme = Theme.of(sheetContext);
        final ColorScheme scheme = theme.colorScheme;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in workspaces)
              Builder(
                builder: (BuildContext context) {
                  final bool isCurrent = item.id == current.id;
                  return Semantics(
                    selected: isCurrent,
                    child: AppSelectionStyle.wrapRow(
                      context: context,
                      selected: isCurrent,
                      child: SizedBox(
                        width: double.infinity,
                        child: Material(
                          type: MaterialType.transparency,
                          child: ListTile(
                            contentPadding: AppSpacing.onlyHorizontalSM,
                            leading: Icon(
                              isCurrent
                                  ? TablerIcons.folder_open
                                  : (item.isExternal
                                        ? TablerIcons.device_mobile
                                        : TablerIcons.folder),
                              color: isCurrent
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            title: Text(
                              item.name,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: isCurrent
                                    ? scheme.primary
                                    : scheme.onSurface,
                                fontWeight: isCurrent
                                    ? AppTypography.weightMedium
                                    : AppTypography.weightRegular,
                              ),
                            ),
                            subtitle: Text(
                              isCurrent
                                  ? '当前会话使用'
                                  : (item.isExternal
                                        ? '外部目录（SAF）'
                                        : '应用内目录'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            onTap: () =>
                                Navigator.pop(sheetContext, item.id),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            const Divider(height: 1),
            ListTile(
              contentPadding: AppSpacing.onlyHorizontalSM,
              leading: const Icon(TablerIcons.plus),
              title: const Text('新建应用内工作区'),
              onTap: () => Navigator.pop(sheetContext, '__new__'),
            ),
            ListTile(
              contentPadding: AppSpacing.onlyHorizontalSM,
              leading: const Icon(TablerIcons.device_mobile),
              title: const Text('选择手机目录（SAF）'),
              subtitle: const Text('授权后可直接读写该目录'),
              onTap: () => Navigator.pop(sheetContext, '__saf__'),
            ),
          ],
        );
      },
    ),
  );
  if (selected == null || !context.mounted) return null;

  try {
    if (selected == '__new__') {
      return await service.workspaceService.createWorkspace();
    }
    if (selected == '__saf__') {
      final picked = await SafWorkspaceFs.pickDirectory();
      if (picked == null) return null;
      return await service.workspaceService.addSafWorkspace(
        uri: picked.uri,
        name: picked.name,
      );
    }
    for (final item in workspaces) {
      if (item.id == selected) return item;
    }
    return current;
  } catch (error) {
    if (context.mounted) {
      AppDialogs.showError('选择工作区失败：$error');
    }
    return null;
  }
}
