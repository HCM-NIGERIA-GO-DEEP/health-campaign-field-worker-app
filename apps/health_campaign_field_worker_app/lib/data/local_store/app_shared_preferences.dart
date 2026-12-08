import 'package:shared_preferences/shared_preferences.dart';

class AppSharedPreferences {
  static const String isFirstLaunchKey = 'isFirstLaunch';
  static const String userSelectedLocale = 'userSelectedLocale';

  SharedPreferences? _sharedPreferences;

  SharedPreferences get sharedPreferences {
    if (_sharedPreferences == null) {
      throw Exception('SharedPreferences not initialized');
    }

    return _sharedPreferences!;
  }

  static final AppSharedPreferences _instance =
      AppSharedPreferences._internal();

  factory AppSharedPreferences() {
    return _instance;
  }

  AppSharedPreferences._internal();

  Future<void> init() async {
    _sharedPreferences = await SharedPreferences.getInstance();
  }

  bool get isFirstLaunch => sharedPreferences.getBool(isFirstLaunchKey) ?? true;

  String? get getSelectedLocale =>
      sharedPreferences.getString(userSelectedLocale);

  Future<void> appLaunchedFirstTime() async {
    await sharedPreferences.setBool(
      isFirstLaunchKey,
      false,
    );
  }

  Future<void> setSelectedLocale(String localeString) async {
    await sharedPreferences.setString(
      userSelectedLocale,
      localeString,
    );
  }

  static const String lastRunBuildKey = 'lastRunBuild';
  static const String configRefreshPendingKey = 'configRefreshPending';

  /// `version+buildNumber` of the build that ran last. Survives an app
  /// update; gone after clear storage.
  String? get lastRunBuild => sharedPreferences.getString(lastRunBuildKey);

  Future<void> setLastRunBuild(String build) =>
      sharedPreferences.setString(lastRunBuildKey, build);

  /// Set when the build changed; cleared once the project configs are
  /// fetched again (see ProjectConfigRefresher).
  bool get configRefreshPending =>
      sharedPreferences.getBool(configRefreshPendingKey) ?? false;

  Future<void> setConfigRefreshPending(bool pending) =>
      sharedPreferences.setBool(configRefreshPendingKey, pending);

  int? getStockDownsyncTime(String key) => sharedPreferences.getInt(key);

  Future<void> setStockDownsyncTime(String key, int value) async {
    await sharedPreferences.setInt(key, value);
  }
}
