import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../l10n/app_localizations.dart';
import '../models/download_task.dart';
import '../models/work.dart';
import '../services/offline_package_service.dart';
import '../services/download_service.dart';
import '../utils/string_utils.dart';
import '../utils/file_icon_utils.dart';
import '../utils/snackbar_util.dart';
import '../providers/auth_provider.dart';
import 'responsive_dialog.dart';
import 'work_detail/work_download_actions_button.dart';

class FileSelectionDialog extends ConsumerStatefulWidget {
  final Work work;

  const FileSelectionDialog({super.key, required this.work});

  @override
  ConsumerState<FileSelectionDialog> createState() =>
      _FileSelectionDialogState();
}

class _FileSelectionDialogState extends ConsumerState<FileSelectionDialog> {
  final Map<String, bool> _selectedFiles = {}; // hash -> selected
  final Map<String, bool> _downloadedFiles = {}; // hash -> downloaded
  final Map<String, DownloadStatus> _queuedFiles = {};
  final Set<String> _refreshable = {};
  final Set<String> _expandedFolders = {}; // 展开的文件夹路径
  bool _isCheckingDownloads = true;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _initializeSelection();
    _checkDownloadedFiles();
  }

  void _initializeSelection() {
    void processChildren(List<AudioFile> children) {
      for (final file in children) {
        if (file.type == 'file' && file.hash != null) {
          _selectedFiles[file.hash!] = false;
          _downloadedFiles[file.hash!] = false;
        }
        if (file.children != null) {
          processChildren(file.children!);
        }
      }
    }

    if (widget.work.children != null) {
      processChildren(widget.work.children!);
    }
  }

  // 检查已下载的文件
  Future<void> _checkDownloadedFiles() async {
    final downloadService = DownloadService.instance;
    final host = ref.read(authProvider).host;
    final workTasks = await downloadService.getWorkTasks(widget.work.id);
    for (final task in workTasks) {
      if (task.hash != null && task.status != DownloadStatus.failed &&
          task.status != DownloadStatus.completed) {
        _queuedFiles[task.hash!.trim()] = task.status;
        if (task.status != DownloadStatus.downloading &&
            downloadService.needsUrlRefresh(task, host: host)) {
          _refreshable.add(task.hash!.trim());
        }
      }
    }

    // 创建副本以避免并发修改错误
    final hashesToCheck = List<String>.from(_downloadedFiles.keys);

    for (final hash in hashesToCheck) {
      final filePath = await downloadService.getDownloadedFilePath(
        widget.work.id,
        hash,
      );
      if (filePath != null) {
        _downloadedFiles[hash] = true;
      }
    }

    if (mounted) {
      setState(() {
        _isCheckingDownloads = false;
      });
    }
  }

  bool _isUnavailable(String hash) {
    return hash.trim().isEmpty || (_downloadedFiles[hash] ?? false) ||
        (_queuedFiles.containsKey(hash.trim()) && !_refreshable.contains(hash.trim()));
  }

  // 生成文件/文件夹的唯一路径
  String _getItemPath(String parentPath, AudioFile item) {
    final title = item.title;
    return parentPath.isEmpty ? title : '$parentPath/$title';
  }

  // 切换文件夹展开/折叠
  void _toggleFolder(String path) {
    setState(() {
      if (_expandedFolders.contains(path)) {
        _expandedFolders.remove(path);
      } else {
        _expandedFolders.add(path);
      }
    });
  }

  // 切换文件选中状态
  void _toggleFile(String hash) {
    setState(() {
      _selectedFiles[hash] = !(_selectedFiles[hash] ?? false);
    });
  }

  // 切换文件夹选中状态（递归）
  void _toggleFolderSelection(String path, bool selected) {
    void selectInChildren(List<AudioFile> items, String parentPath) {
      for (final item in items) {
        final itemPath = _getItemPath(parentPath, item);

        if (item.type == 'file' && item.hash != null) {
          // 只选择未下载的文件
          if (!_isUnavailable(item.hash!)) {
            _selectedFiles[item.hash!] = selected;
          }
        } else if (item.type == 'folder' && item.children != null) {
          selectInChildren(item.children!, itemPath);
        }
      }
    }

    // 找到目标文件夹并递归选择其中的所有文件
    void findAndSelect(List<AudioFile> items, String currentPath) {
      for (final item in items) {
        final itemPath = _getItemPath(currentPath, item);

        if (itemPath == path && item.children != null) {
          selectInChildren(item.children!, itemPath);
          return;
        }

        if (item.type == 'folder' && item.children != null) {
          findAndSelect(item.children!, itemPath);
        }
      }
    }

    setState(() {
      if (widget.work.children != null) {
        findAndSelect(widget.work.children!, '');
      }
    });
  }

  // 全选/取消全选
  void _toggleSelectAll() {
    // 只考虑未下载的文件
    final availableFiles = _selectedFiles.keys
        .where((hash) => !_isUnavailable(hash))
        .toList();

    if (availableFiles.isEmpty) return;

    final allSelected = availableFiles.every(
      (hash) => _selectedFiles[hash] ?? false,
    );
    setState(() {
      for (final hash in availableFiles) {
        _selectedFiles[hash] = !allSelected;
      }
    });
  }

  // 获取文件夹的选中状态（全选/部分选中/未选中）
  bool? _getFolderSelectionState(AudioFile folder) {
    if (folder.children == null || folder.children!.isEmpty) {
      return false;
    }

    int selectedCount = 0;
    int totalCount = 0;

    void countSelection(List<AudioFile> items) {
      for (final item in items) {
        if (item.type == 'file' && item.hash != null) {
          // 排除已下载的文件
          if (!_isUnavailable(item.hash!)) {
            totalCount++;
            if (_selectedFiles[item.hash!] ?? false) {
              selectedCount++;
            }
          }
        }
        if (item.children != null) {
          countSelection(item.children!);
        }
      }
    }

    countSelection(folder.children!);

    if (totalCount == 0) {
      return false; // 文件夹中所有文件都已下载
    } else if (selectedCount == 0) {
      return false;
    } else if (selectedCount == totalCount) {
      return true;
    } else {
      return null; // 部分选中
    }
  }

  Set<String> _getSelectedFiles() =>
      _selectedFiles.keys.where((hash) => _selectedFiles[hash]!).toSet();

  Future<void> _startDownload() async {
    if (_isSubmitting) return;
    final selected = _getSelectedFiles();
    if (selected.isEmpty) {
      if (mounted) {
        SnackBarUtil.showWarning(context, S.of(context).selectAtLeastOneFile);
      }
      return;
    }

    setState(() => _isSubmitting = true);

    // 获取封面URL
    final authState = ref.read(authProvider);
    final host = authState.host ?? '';
    final token = authState.token ?? '';
    final coverUrl = widget.work.getCoverImageUrl(host, token: token);

    try {
      final result = await OfflinePackageService.instance.makeAvailableOffline(
        work: widget.work,
        selectedHashes: selected,
        host: host,
        token: token,
        coverUrl: coverUrl,
      );
      if (mounted) {
        showDownloadFeedback(context, result);
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;

    if (isLandscape) {
      // 横屏模式：紧凑布局，最大化文件列表空间
      return Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
          maxWidth: MediaQuery.of(context).size.width * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BottomSheetHeader(
              leading: const Icon(Icons.download),
              title: widget.work.title,
              subtitle: _isCheckingDownloads
                  ? null
                  : S
                        .of(context)
                        .downloadedAndSelected(
                          _downloadedFiles.values.where((v) => v).length,
                          _selectedFiles.values.where((v) => v).length,
                        ),
              trailing: [
                TextButton.icon(
                  icon: const Icon(Icons.select_all, size: 16),
                  label: Text(S.of(context).selectAll),
                  onPressed: _toggleSelectAll,
                ),
              ],
            ),

            const Divider(height: 1),

            // 文件列表：最大化显示空间
            Flexible(
              child: _isCheckingDownloads
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 16),
                          Text(S.of(context).checkingDownloadedFiles),
                        ],
                      ),
                    )
                  : widget.work.children == null ||
                        widget.work.children!.isEmpty
                  ? Center(child: Text(S.of(context).noDownloadableFiles))
                  : ListView(
                      children: _buildFileTree(widget.work.children!, 0, ''),
                    ),
            ),
            BottomSheetActionBar(
              secondaryLabel: S.of(context).cancel,
              onSecondaryPressed: () => Navigator.of(context).pop(),
              primaryLabel: S.of(context).downloadN(_getSelectedFiles().length),
              onPrimaryPressed: _isSubmitting
                  ? null
                  : () {
                      _startDownload();
                    },
            ),
          ],
        ),
      );
    }

    // 竖屏模式：保持原有布局
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.8,
        maxWidth: 800,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          BottomSheetHeader(
            leading: const Icon(Icons.download),
            title: S.of(context).selectFilesToDownload,
            subtitle: widget.work.title,
          ),

          // Toolbar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: theme.dividerColor, width: 1),
              ),
            ),
            child: Row(
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.select_all, size: 18),
                  label: Text(S.of(context).selectAll),
                  onPressed: _toggleSelectAll,
                ),
                if (!_isCheckingDownloads)
                  Expanded(
                    child: Text(
                      S
                          .of(context)
                          .downloadedAndSelected(
                            _downloadedFiles.values.where((v) => v).length,
                            _selectedFiles.values.where((v) => v).length,
                          ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // File List
          Flexible(
            child: _isCheckingDownloads
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(S.of(context).checkingDownloadedFiles),
                      ],
                    ),
                  )
                : widget.work.children == null || widget.work.children!.isEmpty
                ? Center(child: Text(S.of(context).noDownloadableFiles))
                : ListView(
                    shrinkWrap: true,
                    children: _buildFileTree(widget.work.children!, 0, ''),
                  ),
          ),

          BottomSheetActionBar(
            secondaryLabel: S.of(context).cancel,
            onSecondaryPressed: () => Navigator.of(context).pop(),
            primaryLabel: S.of(context).downloadN(_getSelectedFiles().length),
            onPrimaryPressed: _isSubmitting
                ? null
                : () {
                    _startDownload();
                  },
          ),
        ],
      ),
    );
  }

  List<Widget> _buildFileTree(
    List<AudioFile> files,
    int level,
    String parentPath,
  ) {
    final widgets = <Widget>[];
    final theme = Theme.of(context);

    for (final file in files) {
      final itemPath = _getItemPath(parentPath, file);

      if (file.type == 'folder' && file.children != null) {
        final isExpanded = _expandedFolders.contains(itemPath);
        final selectionState = _getFolderSelectionState(file);

        // 文件夹行
        widgets.add(
          InkWell(
            onTap: () => _toggleFolder(itemPath),
            child: Padding(
              padding: EdgeInsets.only(left: 4.0 + (level * 16.0), right: 4.0),
              child: Row(
                children: [
                  // 展开/折叠图标
                  SizedBox(
                    width: 32,
                    height: 40,
                    child: Icon(
                      isExpanded
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_right,
                      color: theme.colorScheme.onSurface.withAlpha(153),
                      size: 20,
                    ),
                  ),
                  // 复选框
                  SizedBox(
                    width: 32,
                    height: 40,
                    child: Checkbox(
                      value: selectionState,
                      tristate: true,
                      onChanged: (value) {
                        _toggleFolderSelection(itemPath, value ?? false);
                      },
                    ),
                  ),
                  const SizedBox(width: 4),
                  // 文件夹图标
                  Icon(
                    FileIconUtils.getFileIcon(file),
                    color: FileIconUtils.getFileIconColor(file),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  // 文件夹名称
                  Expanded(
                    child: Text(
                      file.title,
                      style: theme.textTheme.bodyMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        // 如果展开,显示子项
        if (isExpanded) {
          widgets.addAll(_buildFileTree(file.children!, level + 1, itemPath));
        }
      } else if (file.type == 'file') {
        // 文件行
        final hash = file.hash ?? '';
        final isDownloaded = _downloadedFiles[hash] ?? false;
        final status = _queuedFiles[hash.trim()];
        final isUnavailable = _isUnavailable(hash);
        final id = Localizations.localeOf(context).languageCode == 'id';
        final isSelected = _selectedFiles[hash] ?? false;

        widgets.add(
          InkWell(
            onTap: isUnavailable ? null : () => _toggleFile(hash),
            child: Padding(
              padding: EdgeInsets.only(left: 4.0 + (level * 16.0), right: 4.0),
              child: Row(
                children: [
                  // 占位（与文件夹的箭头对齐）
                  const SizedBox(width: 32, height: 40),
                  // 复选框或已下载标识
                  SizedBox(
                    width: 32,
                    height: 40,
                    child: isUnavailable
                        ? Icon(
                            isDownloaded ? Icons.check_circle : Icons.schedule,
                            color: isDownloaded ? Colors.green : Colors.orange,
                            size: 20,
                          )
                        : Checkbox(
                            value: isSelected,
                            onChanged: (_) => _toggleFile(hash),
                          ),
                  ),
                  const SizedBox(width: 4),
                  // 文件图标
                  Icon(
                    FileIconUtils.getFileIcon(file),
                    color: FileIconUtils.getFileIconColor(file),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  // 文件名和大小
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                file.title,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: isUnavailable
                                      ? theme.colorScheme.onSurface.withAlpha(
                                          153,
                                        )
                                      : null,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (isUnavailable) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      (isDownloaded
                                              ? Colors.green
                                              : Colors.orange)
                                          .withAlpha(51),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  isDownloaded
                                      ? S.of(context).downloaded
                                      : switch (status) {
                                          DownloadStatus.paused => S.of(context).downloadStatusPaused,
                                          DownloadStatus.downloading => S.of(context).downloadStatusDownloading,
                                          DownloadStatus.pending => S.of(context).downloadStatusPending,
                                          _ => id ? 'Tidak tersedia' : 'Unavailable',
                                        },
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: isDownloaded
                                        ? Colors.green[700]
                                        : Colors.orange[700],
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (status == DownloadStatus.paused)
                          Text(id ? 'Lanjutkan di Unduhan' : 'Resume in Downloads'),
                        if (file.size != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            formatBytes(file.size!),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurface.withAlpha(153),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
    }

    return widgets;
  }
}
