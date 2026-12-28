import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Compress before base64 and JSON would each copy the full readback.
Map<String, String> previewBytes(Uint8List bytes) => {
  'zlib': base64Encode(ZLibEncoder(level: 1).convert(bytes)),
};
