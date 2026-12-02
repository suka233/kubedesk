// Merges the per-area message files in lib/l10n/src/*.json into the ARB files
// that `flutter gen-l10n` reads.
//
// Each source file maps a message key to
//   {"en": "...", "zh": "...", "desc": "...", "placeholders": {"name": "String"}}
// Keys must be unique across all files. Run from apps/desktop:
//   dart run tool/merge_l10n.dart          (write lib/l10n/app_{en,zh}.arb)
//   dart run tool/merge_l10n.dart --check  (exit 1 if the ARB files are stale)
import 'dart:convert';
import 'dart:io';

const _locales = ['en', 'zh'];

void main(List<String> args) {
  final check = args.contains('--check');
  final srcDir = Directory('lib/l10n/src');
  final files = srcDir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  final seen = <String, String>{};
  final out = {
    for (final l in _locales) l: <String, Object>{'@@locale': l},
  };
  var failed = false;

  for (final file in files) {
    final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    for (final entry in data.entries) {
      final key = entry.key;
      final value = entry.value as Map<String, dynamic>;
      if (seen.containsKey(key)) {
        stderr.writeln('Duplicate key "$key" in ${file.path} and ${seen[key]}');
        failed = true;
        continue;
      }
      seen[key] = file.path;
      for (final l in _locales) {
        final text = value[l];
        if (text is! String) {
          stderr.writeln('Key "$key" in ${file.path} has no "$l" text');
          failed = true;
          continue;
        }
        out[l]![key] = text;
      }
      // Metadata lives only in the template (en) file.
      final meta = <String, Object>{};
      if (value['desc'] is String) meta['description'] = value['desc'] as String;
      final ph = value['placeholders'];
      if (ph is Map) {
        meta['placeholders'] = {
          for (final p in ph.entries) p.key: {'type': p.value as String},
        };
      }
      if (meta.isNotEmpty) out['en']!['@$key'] = meta;
    }
  }
  if (failed) exit(1);

  const encoder = JsonEncoder.withIndent('  ');
  var stale = false;
  for (final l in _locales) {
    final target = File('lib/l10n/app_$l.arb');
    final text = '${encoder.convert(out[l])}\n';
    if (check) {
      if (!target.existsSync() || target.readAsStringSync() != text) {
        stderr.writeln('${target.path} is stale; run: dart run tool/merge_l10n.dart');
        stale = true;
      }
    } else {
      target.writeAsStringSync(text);
    }
  }
  if (stale) exit(1);
}
