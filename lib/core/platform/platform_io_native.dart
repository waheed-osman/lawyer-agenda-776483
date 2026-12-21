import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/material.dart';

bool get isMobilePlatform => io.Platform.isAndroid || io.Platform.isIOS;
bool get isDesktopPlatform => io.Platform.isWindows || io.Platform.isLinux;

class PFile {
  const PFile(this.path);
  final String path;

  PDir get parent => PDir(io.File(path).parent.path);

  Future<bool> exists() => io.File(path).exists();
  Future<int> length() => io.File(path).length();
  Future<Uint8List> readAsBytes() => io.File(path).readAsBytes();
  Future<String> readAsString() => io.File(path).readAsString();
  Future<void> writeAsBytes(List<int> bytes, {bool flush = false}) async {
    await io.File(path).writeAsBytes(bytes, flush: flush);
  }

  Future<void> writeAsString(String contents, {bool flush = false}) async {
    await io.File(path).writeAsString(contents, flush: flush);
  }

  Future<PFile> copy(String newPath) async {
    final f = await io.File(path).copy(newPath);
    return PFile(f.path);
  }

  Future<void> delete() async {
    final f = io.File(path);
    if (await f.exists()) await f.delete();
  }

  DateTime lastModifiedSync() => io.File(path).lastModifiedSync();
  int lengthSync() => io.File(path).lengthSync();
}

class PDir {
  const PDir(this.path);
  final String path;

  Future<bool> exists() => io.Directory(path).exists();
  Future<void> create({bool recursive = false}) async {
    await io.Directory(path).create(recursive: recursive);
  }

  Stream<PFile> list() async* {
    await for (final e in io.Directory(path).list()) {
      if (e is io.File) yield PFile(e.path);
    }
  }

  List<PFile> listFilesSync() =>
      io.Directory(path).listSync().whereType<io.File>().map((f) => PFile(f.path)).toList();
}

Widget platformImageFile(
  String path, {
  double? width,
  double? height,
  BoxFit? fit,
  Widget Function(BuildContext, Object, StackTrace?)? errorBuilder,
}) =>
    Image.file(
      io.File(path),
      width: width,
      height: height,
      fit: fit,
      errorBuilder: errorBuilder,
    );
