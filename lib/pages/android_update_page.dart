import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/android_update_service.dart';

class AndroidUpdatePage extends StatefulWidget {
  const AndroidUpdatePage({super.key});

  @override
  State<AndroidUpdatePage> createState() => _AndroidUpdatePageState();
}

class _AndroidUpdatePageState extends State<AndroidUpdatePage> {
  ({AndroidReleaseManifest manifest, Uri apk})? _update;
  String _message = '从融合仓的发布页检查手机版更新。';
  bool _busy = false;

  Future<void> _run(String status, Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = status;
    });
    try {
      await operation();
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on StateError catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _message = error.message ?? '系统拒绝安装更新');
    } catch (_) {
      if (mounted) setState(() => _message = '更新失败，请检查网络或安装权限后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _check() => _run('正在检查更新…', () async {
        _update = null;
        final update = await AndroidUpdateService.check();
        if (!mounted) return;
        setState(() {
          _update = update;
          _message = update == null
              ? '当前已是最新版本'
              : '可更新到 ${update.manifest.version}+${update.manifest.buildNumber}';
        });
      });

  Future<void> _install() => _run('正在下载并校验 ARM64 安装包…', () async {
        final update = _update;
        if (update == null) return;
        await AndroidUpdateService.downloadAndInstall(
            update.manifest, update.apk);
        if (mounted) setState(() => _message = '安装包已校验，请在系统页面确认安装');
      });

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('手机版更新')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          Text(AndroidUpdateService.isConfigured ? _message : '当前安装包尚未配置发布源'),
          if (_busy)
            const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: LinearProgressIndicator()),
          const SizedBox(height: 16),
          OutlinedButton(
              onPressed:
                  !_busy && AndroidUpdateService.isConfigured ? _check : null,
              child: const Text('检查更新')),
          if (_update != null)
            FilledButton(
                onPressed: _busy ? null : _install,
                child: const Text('下载并校验安装包')),
        ]),
      );
}
