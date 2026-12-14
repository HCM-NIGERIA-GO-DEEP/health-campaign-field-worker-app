/// How much free storage a download needs before it may start.
///
/// The download is refused with `DownloadInsufficientStorage` when free
/// space is below [fileCopies] × the file size + [extraBytes], less the
/// bytes of the file already on disk. A device with no space left fails
/// every other write (databases, settings) too, so the extra amount keeps
/// room for the app itself.
class FreeSpaceRule {
  const FreeSpaceRule({this.fileCopies = 1, this.extraBytes = 0})
      : assert(fileCopies >= 1),
        assert(extraBytes >= 0);

  /// Copies of the file that must fit: 2 for an APK, since Android copies
  /// it again into its install session.
  final int fileCopies;

  /// Free space that must stay after all copies are written.
  final int extraBytes;

  /// Free bytes needed for a file of [totalBytes] with [bytesOnDisk]
  /// already downloaded. 0 when the size is not known.
  int neededBytes({required int totalBytes, int bytesOnDisk = 0}) {
    if (totalBytes <= 0) return 0;
    final needed = fileCopies * totalBytes + extraBytes - bytesOnDisk;
    return needed < 0 ? 0 : needed;
  }
}
