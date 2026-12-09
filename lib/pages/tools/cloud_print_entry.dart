import 'package:flutter/material.dart';
import '../../services/campus_network/campus_webvpn.dart';
import '../../services/campus/cloud_print.dart';
import 'cloud_print_page.dart';

class CloudPrintEntry {
  static const _portal = 'http://zzwy.cwxu.edu.cn:9130';

  static Future<Uri> address({
    required bool scans,
    required bool viaWebVpn,
  }) async {
    final page = scans
        ? '$_portal/client/new/cprintPc/scanDoc.html'
        : '$_portal/api/client/new/cprintPc/printDoc.html';
    if (!viaWebVpn) return Uri.parse(page);

    final wrapped = Uri.parse(await CampusWebVpnService.wrapUrl(page));
    if (wrapped.scheme != 'https' ||
        wrapped.host != Uri.parse(CampusWebVpnService.gateway).host ||
        wrapped.port != 443 ||
        wrapped.userInfo.isNotEmpty) {
      throw const FormatException('云打印 WebVPN 链接无效');
    }
    return wrapped;
  }

  static Future<void> open(BuildContext context) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const CloudPrintPage(openWebsite: openWebsite),
        ),
      );

  static Future<void> openWebsite(BuildContext context,
      {required bool scans, required bool vpn}) async {
    try {
      final uri = await address(scans: scans, viaWebVpn: vpn);
      if (!context.mounted) return;
      await CloudPrint.channel.invokeMethod<void>('open', uri.toString());
      return;
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法打开图书馆云打印网页')),
        );
      }
    }
  }
}
