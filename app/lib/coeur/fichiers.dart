// Petits services de Windows.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

String nomDe(String chemin) => chemin.split(RegExp(r'[\\/]')).last;

final _attributs = Platform.isWindows ? DynamicLibrary.open('kernel32.dll').lookupFunction<Uint32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('GetFileAttributesW') : null;

/// Faux : iCloud garde le fichier en ligne, le lire le téléchargerait.
bool surLeDisque(String chemin) {
  if (_attributs == null) return true;
  final p = chemin.replaceAll('/', r'\').toNativeUtf16();
  try {
    final a = _attributs!(p);
    return a != 0xFFFFFFFF && a & 0x401000 == 0;
  } finally {
    malloc.free(p);
  }
}
