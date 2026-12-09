enum ResourceKind {
  textbook('textbook', '教材'),
  exam('exam_paper', '试卷'),
  answer('answer', '答案');

  const ResourceKind(this.code, this.label);
  final String code;
  final String label;
}

class ResourceFile {
  const ResourceFile({
    required this.id,
    required this.name,
    required this.kind,
    this.uploadId = 0,
    this.parentId = 0,
    this.size = 0,
    this.downloads = 0,
    this.contributor = '',
    this.createdAt = '',
  });

  final int id, uploadId, parentId, size, downloads;
  final String name, contributor, createdAt;
  final ResourceKind kind;

  String get extension => name.toLowerCase().split('.').last;

  static ResourceFile? parse(Map json) {
    final id = resourceInt(json['id']);
    final name = resourceString(json['name']);
    final area = json['area'];
    final kind = switch (area) {
      'textbook' => ResourceKind.textbook,
      'exam_paper' => ResourceKind.exam,
      'answer' => ResourceKind.answer,
      _ => null,
    };
    if (kind == null || name.isEmpty || id <= 0) return null;
    return ResourceFile(
      id: id,
      name: name,
      kind: kind,
      uploadId: resourceInt(json['uploadId']),
      parentId: resourceInt(json['parentId']),
      size: resourceInt(json['size']),
      downloads: resourceInt(json['downloads']),
      contributor: resourceString(json['contributor']),
      createdAt: resourceString(json['createdAt']),
    );
  }

  Map<String, Object> toJson() => {
        'id': id,
        'name': name,
        'area': kind.code,
        'uploadId': uploadId,
        'parentId': parentId,
        'size': size,
        'downloads': downloads,
        'contributor': contributor,
        'createdAt': createdAt,
      };
}

class ResourceCourse {
  ResourceCourse(this.course, this.book, [List<ResourceFile>? files])
      : files = files ?? [];

  final String course, book;
  final List<ResourceFile> files;

  String get key => '${searchKey(course)}\u0001${searchKey(book)}';

  String get latest => files.fold(
      '',
      (latest, file) =>
          latest.compareTo(file.createdAt) < 0 ? file.createdAt : latest);

  static String searchKey(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'\s+'), '');

  bool matches(String query) =>
      searchKey(course).contains(query) || searchKey(book).contains(query);
}

String resourceString(Object? value) => value is String ? value.trim() : '';

int resourceInt(Object? value) => value is int && value > 0 ? value : 0;

String resourceSize(int bytes) => switch (bytes) {
      >= 1048576 => '${(bytes / 1048576).toStringAsFixed(1)} MB',
      >= 1024 => '${(bytes / 1024).toStringAsFixed(1)} KB',
      _ => '$bytes B',
    };
