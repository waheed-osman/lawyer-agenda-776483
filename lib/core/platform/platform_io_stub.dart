import 'dart:typed_data';

import 'package:flutter/material.dart';

bool get isMobilePlatform => false;
bool get isDesktopPlatform => false;

class PFile {
  const PFile(this.path);
  final String path;

  PDir get parent => const PDir('');

  Future<bool> exists() async => false;
  Future<int> length() async => 0;
  Future<Uint8List> readAsBytes() async => Uint8List(0);
  Future<String> readAsString() async => '';
  Future<void> writeAsBytes(List<int> bytes, {bool flush = false}) async {}
  Future<void> writeAsString(String contents, {bool flush = false}) async {}
  Future<PFile> copy(String newPath) async => PFile(newPath);
  Future<void> delete() async {}
  DateTime lastModifiedSync() => DateTime.fromMillisecondsSinceEpoch(0);
  int lengthSync() => 0;
}

class PDir {
  const PDir(this.path);
  final String path;

  Future<bool> exists() async => false;
  Future<void> create({bool recursive = false}) async {}
  Stream<PFile> list() => const Stream<PFile>.empty();
  List<PFile> listFilesSync() => const [];
}

Widget platformImageFile(
  String path, {
  double? width,
  double? height,
  BoxFit? fit,
  Widget Function(BuildContext, Object, StackTrace?)? errorBuilder,
}) =>
    Container(
      width: width,
      height: height,
      color: Colors.black12,
      alignment: Alignment.center,
      child: const Icon(Icons.image_outlined, color: Colors.black45),
    );
