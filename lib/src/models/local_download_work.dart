import '../sources/unified_source_models.dart';
import 'work.dart';

/// A legacy extension download can have a source and title but no permalink.
/// Keep that provenance in local snapshots without inventing an RJ or URL.
class LocalDownloadWork extends Work {
  const LocalDownloadWork({required super.id, required super.title, required this.source});

  final UnifiedSourceKind source;

  @override
  String get displayId => source.label;

  @override
  List<Object?> get props => [...super.props, source];

  @override
  Map<String, dynamic> toJson() => {...super.toJson(), 'localDownloadSource': source.id};

  static Work restore(Map<String, dynamic> json) {
    final work = Work.fromJson(json);
    final key = json['localDownloadSource'];
    if (key == null || work.sourceUrl != null || work.sourceId != null) return work;
    final source = UnifiedSourceKind.values.where((s) => s.id == key).firstOrNull;
    if (source == null || source == UnifiedSourceKind.asmrOne) return work;
    return LocalDownloadWork(id: work.id, title: work.title, source: source);
  }
}
