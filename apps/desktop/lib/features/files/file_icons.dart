import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Icon for a directory entry, chosen by extension group.
IconData iconForEntry(FileEntry entry) {
  if (entry.isDir) return Icons.folder_rounded;
  final dot = entry.name.lastIndexOf('.');
  final ext = dot <= 0 ? '' : entry.name.substring(dot + 1).toLowerCase();
  return switch (ext) {
    'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'heic' || 'bmp' || 'svg' => Icons.image_outlined,
    'mp4' || 'mov' || 'mkv' || 'avi' || 'webm' => Icons.movie_outlined,
    'mp3' || 'wav' || 'flac' || 'm4a' || 'ogg' => Icons.music_note_outlined,
    'zip' || 'gz' || 'tar' || '7z' || 'rar' || 'xz' || 'dmg' || 'iso' => Icons.folder_zip_outlined,
    'xls' || 'xlsx' || 'csv' || 'numbers' => Icons.table_chart_outlined,
    'ppt' || 'pptx' || 'key' => Icons.slideshow_outlined,
    'dart' ||
    'rs' ||
    'ts' ||
    'js' ||
    'json' ||
    'yaml' ||
    'yml' ||
    'toml' ||
    'py' ||
    'sh' ||
    'c' ||
    'cpp' ||
    'h' ||
    'html' ||
    'css' => Icons.code_rounded,
    'exe' || 'msi' || 'app' || 'bat' => Icons.settings_applications_outlined,
    'pdf' || 'doc' || 'docx' || 'txt' || 'md' || 'rtf' || 'pages' => Icons.description_outlined,
    _ => Icons.insert_drive_file_outlined,
  };
}
