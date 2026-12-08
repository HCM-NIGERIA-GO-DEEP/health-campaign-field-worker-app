/// The key-value store the resumable-download store needs. Kept as an
/// interface as a test seam; real usage is backed by
/// `FileJsonKeyValueStore`.
abstract interface class JsonKeyValueStore {
  Future<T?> readJson<T>(String key, T Function(Map<String, dynamic> json) decoder);

  Future<void> writeJson<T>(
    String key,
    T value,
    Map<String, dynamic> Function(T value) encoder,
  );

  Future<void> delete(String key);
}
