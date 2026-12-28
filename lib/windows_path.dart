import 'dart:ffi';
import 'package:ffi/ffi.dart';

// Use kernel32 directly so the same file guards run in the Flutter test host
// and in the installed runner. BY_HANDLE_FILE_INFORMATION contains 13 DWORDs.
final _kernel = DynamicLibrary.open('kernel32.dll');
final _open = _kernel
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        IntPtr,
        Uint32,
        Uint32,
        IntPtr,
      ),
      int Function(Pointer<Utf16>, int, int, int, int, int, int)
    >('CreateFileW');
final _info = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetFileInformationByHandle');
final _close = _kernel
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
final _lastError = _kernel.lookupFunction<Uint32 Function(), int Function()>(
  'GetLastError',
);

bool safeWindowsPath(String input) {
  if (!RegExp(r'^[a-zA-Z]:\\').hasMatch(input)) return false;
  // Resolve the FFI symbol before the first failed CreateFileW call.
  final lastError = _lastError;
  var path = input;
  final fields = calloc<Uint32>(13);
  try {
    while (path.length > 3) {
      final name = path.toNativeUtf16();
      try {
        // FILE_READ_ATTRIBUTES, shared read/write/delete, OPEN_EXISTING,
        // FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS.
        final handle = _open(name, 0x80, 7, 0, 3, 0x02200000, 0);
        if (handle == -1) {
          final error = lastError();
          if (error != 2 && error != 3) return false;
        } else {
          try {
            if (_info(handle, fields) == 0) return false;
            final attr = fields[0];
            if (attr & 0x400 != 0 || attr & 0x10 == 0 && fields[10] != 1) {
              return false;
            }
          } finally {
            _close(handle);
          }
        }
      } finally {
        calloc.free(name);
      }
      path = path.substring(0, path.lastIndexOf(r'\'));
    }
    return true;
  } finally {
    calloc.free(fields);
  }
}
