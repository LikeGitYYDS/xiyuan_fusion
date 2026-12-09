import '../models/notice_channel.dart';
import '../models/school_notice.dart';
import 'campus_info_service.dart';
import 'school_notice_service.dart';

typedef DigestEntry = ({
  String readId,
  String title,
  String date,
  SchoolNotice? notice,
  NoticeChannel? channel,
  CampusInfoItem? info,
});

class CampusMessageDigest {
  static Future<List<DigestEntry>> fromCache(
      List<NoticeChannel> channels) async {
    final school = await SchoolNoticeService.loadCachedList();
    final items = await Future.wait([
      for (final channel in channels)
        CampusInfoService.loadCachedList(channel.id),
    ]);
    return recent(
        school,
        {
          for (var index = 0; index < channels.length; index++)
            channels[index]: items[index],
        },
        DateTime.now());
  }

  static List<DigestEntry> recent(List<SchoolNotice> school,
      Map<NoticeChannel, List<CampusInfoItem>> channels, DateTime now) {
    final from = DateTime(now.year, now.month, now.day - 1);
    final to = DateTime(now.year, now.month, now.day + 1);
    DateTime? parseDate(String date) =>
        DateTime.tryParse(date.trim().replaceAll('/', '-'))?.toLocal();
    bool included(String date) {
      final day = parseDate(date);
      return day != null && !day.isBefore(from) && day.isBefore(to);
    }

    final byReadId = <String, DigestEntry>{
      for (final notice in school)
        if (included(notice.date))
          'school_${notice.id}': (
            readId: 'school_${notice.id}',
            title: notice.title,
            date: notice.date,
            notice: notice,
            info: null,
            channel: null,
          ),
      for (final channel in channels.entries)
        for (final info in channel.value)
          if (included(info.date))
            '${channel.key.id}_${info.id}': (
              readId: '${channel.key.id}_${info.id}',
              title: info.title,
              date: info.date,
              notice: null,
              info: info,
              channel: channel.key,
            ),
    };
    return byReadId.values.toList()
      ..sort((a, b) => parseDate(b.date)!.compareTo(parseDate(a.date)!));
  }
}
