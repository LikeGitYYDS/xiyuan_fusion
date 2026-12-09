import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/models/notice_channel.dart';
import 'package:xiyuan_pocket/models/school_notice.dart';
import 'package:xiyuan_pocket/services/campus_info_service.dart';
import 'package:xiyuan_pocket/services/campus_message_digest.dart';

void main() {
  test('近两天合并离线消息时保留各渠道原有已读键', () {
    const channel = NoticeChannel(id: 'news', name: '校园资讯');
    const school =
        SchoolNotice(id: '1', title: '教务公告', date: '2026-12-06', url: '');
    const old =
        SchoolNotice(id: '2', title: '过期公告', date: '2026-12-05', url: '');
    const info = CampusInfoItem(
        id: '1', title: '校园通知', date: '2026/12/07', url: '', column: 'news');
    final result = CampusMessageDigest.recent([
      school,
      school,
      old
    ], {
      channel: [info],
    }, DateTime(2026, 12, 7, 19));
    expect(result.map((item) => item.readId), ['news_1', 'school_1']);
    expect(result.last.notice, school);
  });
}
