import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/ocs/ocs_desktop_service.dart';
import '../../services/ocs/ocs_review_store.dart';
import '../../services/ocs/ocs_space_store.dart';
import '../../theme/app_theme.dart';

enum OcsWindowMode { embedded, external }

/// OCS Desktop 服务页。
///
/// 这里不重画 OCS：原版 Electron 管理界面的窗口被原生宿主挂到下方内容区，
/// 浏览器环境、配置、脚本、多窗口都与官方客户端一致。Flutter 只负责工具栏、
/// 内容区矩形、隐藏/恢复和退出提示。
class OcsDesktopPage extends StatefulWidget {
  const OcsDesktopPage({super.key, required this.mode});

  final OcsWindowMode mode;

  static Future<OcsWindowMode?> chooseWindowMode(BuildContext context) {
    return showDialog<OcsWindowMode>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('选择 OCS Desktop 打开方式'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.desktop_windows_outlined),
              title: const Text('独立窗口'),
              subtitle: const Text('在桌面上单独打开，可移动窗口'),
              onTap: () => Navigator.pop(dialogContext, OcsWindowMode.external),
            ),
            ListTile(
              leading: const Icon(Icons.web_asset_outlined),
              title: const Text('内嵌'),
              subtitle: const Text('固定在掌上锡院的内容区'),
              onTap: () => Navigator.pop(dialogContext, OcsWindowMode.embedded),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  @override
  State<OcsDesktopPage> createState() => _OcsDesktopPageState();
}

class _OcsDesktopPageState extends State<OcsDesktopPage>
    with WidgetsBindingObserver {
  final GlobalKey _contentKey = GlobalKey();
  Timer? _poll;
  OcsComponentInfo? _component;
  OcsDesktopStatus _status = OcsDesktopStatus.stopped;
  String _spaceKey = OcsSpace.guest;
  String _spacePath = '';
  Rect? _lastRect;
  String? _failure;
  bool _starting = true;
  bool _polling = false;
  bool _overlayOpen = false;
  bool _disposed = false;

  bool get _embedInApp => widget.mode == OcsWindowMode.embedded;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _boot();
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // 离开页面只隐藏，保留登录与正在运行的浏览器；真正退出由窗口关闭确认处理。
    unawaited(OcsDesktopService.hide());
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (_embedInApp) _schedulePresentation(force: true);
  }

  Future<void> _boot() async {
    if (!OcsDesktopService.supported) {
      setState(() {
        _starting = false;
        _failure = 'OCS Desktop 只在 Windows 桌面版提供。';
      });
      return;
    }
    setState(() {
      _starting = true;
      _failure = null;
    });
    try {
      final component = await OcsDesktopService.loadComponentInfo();
      final spaceKey = await OcsSpace.currentKey();
      final spaceDir = await OcsSpace.directoryFor(spaceKey);
      final current = await OcsDesktopService.status();
      final next = current.running ? current : await OcsDesktopService.start();
      if (!mounted) return;
      setState(() {
        _component = component;
        _spaceKey = spaceKey;
        _spacePath = '${spaceDir.path}${Platform.pathSeparator}ocs-desktop';
        _status = next;
        _starting = false;
      });
      _startPolling();
      _schedulePresentation(force: true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _failure = error is OcsDesktopException ? error.message : '$error';
      });
    }
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(
      const Duration(milliseconds: 900),
      (_) => _pollOnce(),
    );
  }

  Future<void> _pollOnce() async {
    if (_polling || _disposed) return;
    _polling = true;
    try {
      final next = await OcsDesktopService.status();
      if (!mounted) return;
      final changed = next.running != _status.running ||
          next.ready != _status.ready ||
          next.embedded != _status.embedded ||
          next.windowFound != _status.windowFound ||
          next.browserCount != _status.browserCount ||
          next.processId != _status.processId;
      if (changed) setState(() => _status = next);
      if (next.ready && !_overlayOpen && _failure == null) {
        _schedulePresentation();
      }
    } catch (error) {
      if (mounted && _failure == null) {
        setState(() => _failure = '读取 OCS 状态失败：$error');
      }
    } finally {
      _polling = false;
    }
  }

  void _schedulePresentation({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_presentWindow(force: force));
    });
  }

  Future<void> _presentWindow({bool force = false}) async {
    if (!mounted || _overlayOpen || !_status.ready) return;
    if (ModalRoute.of(this.context)?.isCurrent != true) return;
    if (!_embedInApp) {
      if (force || _status.embedded || !_status.windowFound) {
        await _presentExternal();
      }
      return;
    }
    final context = _contentKey.currentContext;
    final box = context?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final origin = box.localToGlobal(Offset.zero);
    final ratio = MediaQuery.devicePixelRatioOf(this.context);
    final rect = Rect.fromLTWH(
      origin.dx * ratio,
      origin.dy * ratio,
      box.size.width * ratio,
      box.size.height * ratio,
    );
    if (rect.width < 2 || rect.height < 2) return;
    if (!force && _lastRect == rect && _status.embedded) return;
    _lastRect = rect;
    try {
      final next = _status.embedded && !force
          ? _status
          : await OcsDesktopService.embed(rect);
      if (!mounted) return;
      setState(() {
        _status = next;
        _failure = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _failure = error is OcsDesktopException ? error.message : '$error';
      });
    }
  }

  Future<void> _suspendHost() async {
    _overlayOpen = true;
    await OcsDesktopService.hide();
  }

  void _resumeHost() {
    _overlayOpen = false;
    if (_embedInApp) _schedulePresentation(force: true);
  }

  Future<void> _returnToServices() async {
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    await _suspendHost().timeout(
      const Duration(milliseconds: 300),
      onTimeout: () {},
    );
    if (!mounted || !route.isCurrent) return;
    await Navigator.of(context).maybePop();
    if (mounted && route.isCurrent) _resumeHost();
  }

  Future<void> _restart() async {
    await _suspendHost();
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重启 OCS Desktop'),
        content: const Text(
          '会结束内置 OCS 及其启动的浏览器，然后重新打开原版管理界面。'
          '已保存的浏览器环境与配置不会删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('重启'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      _resumeHost();
      return;
    }
    setState(() {
      _starting = true;
      _failure = null;
    });
    try {
      await OcsDesktopService.stop();
      if (!mounted) return;
      final next = await OcsDesktopService.start();
      if (!mounted) return;
      setState(() {
        _status = next;
        _starting = false;
      });
      _startPolling();
      _schedulePresentation(force: true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _failure = error is OcsDesktopException ? error.message : '$error';
      });
    } finally {
      _overlayOpen = false;
    }
  }

  Future<void> _showDiagnostics() async {
    await _suspendHost();
    if (!mounted) return;
    final report = _diagnosticText();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('OCS Desktop 诊断'),
        content: SizedBox(
          width: 620,
          child: SingleChildScrollView(
            child: SelectableText(
              report,
              style: const TextStyle(fontSize: 12, height: 1.55),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (dialogContext.mounted) Navigator.pop(dialogContext);
            },
            child: const Text('复制并关闭'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (mounted) _resumeHost();
  }

  String _diagnosticText() {
    final component = _component;
    final dataRoot = _status.dataRoot.isNotEmpty ? _status.dataRoot : '（未启动）';
    final lines = <String>[
      'OCS Desktop（随包原版客户端）',
      '上游版本：${component?.version.isNotEmpty == true ? component!.version : '未知'}',
      '上游提交：${component?.commit.isNotEmpty == true ? component!.commit : '未知'}',
      '内置浏览器：${component?.chromeVersion.isNotEmpty == true ? component!.chromeVersion : '未知'}',
      '组件目录：${component?.directory ?? OcsDesktopService.componentDirectory().path}',
      '当前空间：$_spaceLabel（$_spaceKey）',
      '进程状态：${_status.running ? '运行中' : '未运行'}',
      '进程号：${_status.processId}',
      '界面已加载：${_status.ready}',
      '同窗承载：${_status.embedded}',
      '浏览器进程：${_status.browserCount}',
      '数据目录：$dataRoot',
      '最后提示：${_status.error.isEmpty ? '无' : _status.error}',
      if (component != null && component.assetSha256.isNotEmpty)
        '发行资产 SHA256：${component.assetSha256}',
    ];
    return lines.join('\n');
  }

  Future<void> _openDataFolder() async {
    final opened = await OcsDesktopService.openDataFolder();
    if (!mounted) return;
    if (!opened) {
      setState(() => _failure = 'OCS 数据目录还没有生成，请先启动客户端。');
    }
  }

  String get _spaceLabel => _spaceKey == OcsSpace.guest ? '访客空间' : '教务账号空间';

  /// 清理当前空间的浏览器环境、脚本与配置。
  ///
  /// 只删本空间目录，不碰学生自己安装的 OCS，也不影响其他教务账号的空间。
  Future<void> _wipeSpace() async {
    await _suspendHost();
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('清理$_spaceLabel的 OCS 数据'),
        content: Text(
          '会先关闭内置 OCS，然后删除这个空间的浏览器环境、脚本、配置和登录状态。\n\n'
          '删除后无法恢复；已安装的独立版 OCS 和其他教务账号的数据不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (confirmed != true) {
      _resumeHost();
      return;
    }
    setState(() {
      _starting = true;
      _failure = null;
    });
    _poll?.cancel();
    try {
      await OcsDesktopService.stop();
      await OcsStorageWipe.wipeSpace(
        _spaceKey,
        openStore: OcsReviewStore.active,
      );
      if (mounted) await _boot();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _failure = error is OcsDesktopException
            ? error.message
            : '清理没有完成，可以稍后重试：$error';
      });
    } finally {
      _overlayOpen = false;
    }
  }

  Future<void> _presentExternal() async {
    try {
      final next = await OcsDesktopService.presentExternal();
      if (!mounted) return;
      setState(() {
        _status = next;
        _failure = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _failure = error is OcsDesktopException ? error.message : '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.scaffoldColor,
      appBar: AppBar(
        backgroundColor: context.surfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: _returnToServices,
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: context.textPrimary,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                Icons.ondemand_video_rounded,
                size: 18,
                color: context.isDark ? Colors.black : Colors.white,
              ),
            ),
            const SizedBox(width: 10),
            const Text(
              'OCS Desktop',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 10),
            _StatusChip(
                status: _status, starting: _starting, failure: _failure),
          ],
        ),
        actions: [
          Tooltip(
            message: _spacePath.isEmpty ? '当前 OCS 空间' : '当前 OCS 空间：$_spacePath',
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Center(
                child: Text(
                  _spaceLabel,
                  style: TextStyle(fontSize: 12, color: context.textSecondary),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '诊断信息',
            onPressed: _showDiagnostics,
            icon: const Icon(Icons.fact_check_outlined),
          ),
          IconButton(
            tooltip: '打开数据目录',
            onPressed: _openDataFolder,
            icon: const Icon(Icons.folder_open_rounded),
          ),
          PopupMenuButton<String>(
            tooltip: '更多',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (value) {
              if (value == 'wipe') _wipeSpace();
            },
            itemBuilder: (menuContext) => [
              PopupMenuItem<String>(
                value: 'wipe',
                child: Row(
                  children: [
                    Icon(Icons.delete_outline_rounded,
                        size: 18, color: menuContext.textSecondary),
                    const SizedBox(width: 10),
                    Text('清理$_spaceLabel数据'),
                  ],
                ),
              ),
            ],
          ),
          IconButton(
            tooltip: '重启 OCS Desktop',
            onPressed: _starting ? null : _restart,
            icon: const Icon(Icons.restart_alt_rounded),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Container(
            key: _contentKey,
            color: context.surfaceColor,
            child: _buildPlaceholder(context),
          ),
        ),
      ),
    );
  }

  Widget _buildPlaceholder(BuildContext context) {
    if (_starting) {
      return _centered(
        context,
        icon: Icons.hourglass_top_rounded,
        title: '正在准备 OCS Desktop',
        message: '首次启动会初始化环境；之后就绪后直接进入原版管理界面。',
        showProgress: true,
      );
    }
    if (_failure != null) {
      return _centered(
        context,
        icon: Icons.error_outline_rounded,
        title: 'OCS Desktop 无法打开',
        message: _failure!,
        actions: [
          FilledButton.icon(
            onPressed: _boot,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('重试'),
          ),
        ],
      );
    }
    if (!_status.running) {
      return _centered(
        context,
        icon: Icons.power_settings_new_rounded,
        title: 'OCS Desktop 已经退出',
        message: '浏览器环境与配置已保存在本机，重新启动不会丢失。',
        actions: [
          FilledButton.icon(
            onPressed: _boot,
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('启动'),
          ),
        ],
      );
    }
    if (!_embedInApp &&
        _status.ready &&
        _status.windowFound &&
        !_status.embedded) {
      return _centered(
        context,
        icon: Icons.desktop_windows_outlined,
        title: 'OCS Desktop 已在独立窗口打开',
        message: '可返回服务页，OCS 窗口会继续运行。',
        actions: [
          OutlinedButton(
            onPressed: _presentExternal,
            child: const Text('切到 OCS Desktop'),
          ),
        ],
      );
    }
    if (_embedInApp && _status.ready && !_status.embedded) {
      return _centered(
        context,
        icon: Icons.open_in_full_rounded,
        title: '管理界面已就绪',
        message: _failure ?? '正在把原版 OCS 管理界面放进当前内容区；窗口尺寸变化会自动跟随。',
        showProgress: true,
        actions: [
          OutlinedButton(
            onPressed: () => _schedulePresentation(force: true),
            child: const Text('重新嵌入'),
          ),
        ],
      );
    }
    if (_embedInApp && _status.ready) {
      // 正常情况下原生 OCS 窗口已经覆盖这块区域，这里只作为加载/透明过渡。
      return const SizedBox.expand();
    }
    return _centered(
      context,
      icon: Icons.hourglass_bottom_rounded,
      title: '正在加载原版管理界面',
      message: _embedInApp ? '加载完成后会显示在内容区。' : '加载完成后会打开独立窗口。',
      showProgress: true,
    );
  }

  Widget _centered(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String message,
    bool showProgress = false,
    List<Widget> actions = const [],
  }) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showProgress) ...[
                const SizedBox(
                  width: 30,
                  height: 30,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(height: 18),
              ] else ...[
                Icon(icon, size: 34, color: context.textSecondary),
                const SizedBox(height: 14),
              ],
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: context.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  color: context.textSecondary,
                ),
              ),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 20),
                Wrap(spacing: 10, runSpacing: 10, children: actions),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.status,
    required this.starting,
    required this.failure,
  });

  final OcsDesktopStatus status;
  final bool starting;
  final String? failure;

  @override
  Widget build(BuildContext context) {
    final (label, color) = starting
        ? ('启动中', const Color(0xFF6B7280))
        : failure != null
            ? ('异常', const Color(0xFFB91C1C))
            : status.embedded
                ? ('原版同窗', const Color(0xFF15803D))
                : status.ready && status.windowFound
                    ? ('独立窗口', const Color(0xFFB45309))
                    : status.running
                        ? ('加载中', const Color(0xFF6B7280))
                        : ('未运行', const Color(0xFF6B7280));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
