import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/ocs/course_platform.dart';

void main() {
  group('课程地址归类', () {
    test('课程页保留课程标识，丢掉票据类参数', () {
      final link = classifyCourseUrl(
        'https://mooc1.chaoxing.com/mycourse/studentcourse'
        '?courseid=123&clazzid=456&enc=abc&ticket=XYZ&sign=deadbeef&ut=t',
      );
      expect(link, isNotNull);
      expect(link!.platformId, 'chaoxing');
      expect(link.isCoursePath, isTrue);
      final q = link.uri.queryParameters;
      expect(q['courseid'], '123');
      expect(q['clazzid'], '456');
      expect(q.containsKey('enc'), isFalse, reason: 'enc 换机器就失效，不进书签');
      expect(q.containsKey('ticket'), isFalse);
      expect(q.containsKey('sign'), isFalse);
      expect(q.containsKey('ut'), isFalse);
    });

    test('协议统一升级成 https', () {
      final link = classifyCourseUrl('http://mooc1.chaoxing.com/course/1?courseid=1');
      expect(link!.uri.scheme, 'https');
    });

    test('登录页 / 通行证页不算课程地址', () {
      final link = classifyCourseUrl('https://passport2.chaoxing.com/login?refer=x');
      expect(link, isNotNull);
      expect(link!.isCoursePath, isFalse);
      expect(isResumableCourseUrl(link.uri.toString()), isFalse);
    });

    test('非课程路径、无课程标识都不进「继续学习」', () {
      expect(
        isResumableCourseUrl('https://mooc1.chaoxing.com/mycourse/studentcourse'),
        isFalse,
        reason: '没有 courseid 之类的稳定标识，重开只会落到首页',
      );
      expect(
        isResumableCourseUrl(
          'https://mooc1.chaoxing.com/mycourse/studentcourse?courseid=1&clazzid=2',
        ),
        isTrue,
      );
    });

    test('外部域名一律拒收', () {
      expect(classifyCourseUrl('https://evil.example.com/course/1?courseid=1'), isNull);
      expect(classifyCourseUrl('https://chaoxing.com.evil.com/course/1'), isNull);
      expect(classifyCourseUrl('javascript:alert(1)'), isNull);
      expect(classifyCourseUrl('not a url'), isNull);
      expect(classifyCourseUrl(''), isNull);
    });

    test('子域算同平台', () {
      expect(
        classifyCourseUrl('https://mooc1-1.chaoxing.com/course/1?courseid=1'),
        isNotNull,
      );
    });

    test('平台状态如实标注：未实测不算已内嵌', () {
      expect(chaoxingPlatform.status, OcsPlatformStatus.pending);
      expect(chaoxingPlatform.embeddedReady, isFalse);
      expect(platformById('chaoxing'), isNotNull);
      expect(platformById('nope'), isNull);
    });
  });
}
