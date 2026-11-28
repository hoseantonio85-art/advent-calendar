import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/calendar.dart';
import 'host.dart';

abstract interface class AdventBoolStorage {
  Future<bool?> read(String key);
  Future<void> write(String key, bool value);
}

class PreferencesBoolStorage implements AdventBoolStorage {
  PreferencesBoolStorage({SharedPreferencesAsync? preferences})
      : _preferences = preferences ?? SharedPreferencesAsync();
  final SharedPreferencesAsync _preferences;
  @override
  Future<bool?> read(String key) => _preferences.getBool(key);
  @override
  Future<void> write(String key, bool value) => _preferences.setBool(key, value);
}

/// One persistent key per day: concurrent opens never overwrite another day.
/// The host must use a stable, non-secret user id and replace this on logout.
class LocalAdventRepository implements ProgressRepository, SavedAdviceRepository, SurpriseRepository {
  LocalAdventRepository({required this.storage, required this.calendar, required String userId})
      : _scope = base64Url.encode(utf8.encode(userId)) {
    if (userId.isEmpty) throw ArgumentError.value(userId, 'userId');
  }
  LocalAdventRepository._bound(this.storage, this.calendar, this._scope);

  /// Projects the same persistent facts onto a new snapshot of this campaign.
  LocalAdventRepository withCalendar(AdventCalendar snapshot) =>
      identical(calendar, snapshot) ? this : LocalAdventRepository._bound(storage, snapshot, _scope);

  static final _claims=<String,Future<void>>{};
  @override
  Future<Set<String>> readSurprises(String campaignId)=>_read(campaignId,'revealed',calendar.days.where((d)=>d.revealOnDate));
  @override
  Future<bool> claimSurprise(String campaignId,String dayId) async {
    if(!_day(dayId).revealOnDate)throw ArgumentError('Not a surprise');
    final key=_key(campaignId,'revealed',dayId),previous=_claims[_key(campaignId,'revealed',dayId)]??Future<void>.value();
    var first=false;
    final task=previous.catchError((_){}).then((_)async{if(await storage.read(key)!=true){await storage.write(key,true);first=true;}});
    _claims[key]=task;
    try{await task;return first;}finally{if(identical(_claims[key],task))_claims.remove(key);}
  }
  final AdventBoolStorage storage;
  final AdventCalendar calendar;
  final String _scope;
  String _key(String campaign, String group, String id) {
    if (campaign != AdventProgress.campaignId) throw ArgumentError.value(campaign, 'campaign');
    return 'advent.v1.$_scope.$campaign.$group.$id';
  }
  AdventDay _day(String id) => calendar.days.firstWhere((d) => d.id == id,
      orElse: () => throw ArgumentError.value(id, 'dayId'));
  Future<Set<String>> _read(String campaign, String group, Iterable<AdventDay> days) async {
    final ids = await Future.wait(days.map((day) async =>
      await storage.read(_key(campaign, group, day.id)) == true ? day.id : null));
    return ids.whereType<String>().toSet();
  }
  @override
  Future<Set<String>> read(String campaignId) => _read(campaignId, 'opened', calendar.days);
  @override
  Future<void> recordOpened(String campaignId, String dayId) {
    _day(dayId);
    return storage.write(_key(campaignId, 'opened', dayId), true);
  }
  @override
  Future<Set<String>> readSaved(String campaignId) =>
      _read(campaignId, 'saved', calendar.days.where((d) => d.kind == DayKind.advice));
  @override
  Future<void> setSaved(String campaignId, String dayId, bool saved) {
    if (_day(dayId).kind != DayKind.advice) throw ArgumentError('Only advice can be saved');
    return storage.write(_key(campaignId, 'saved', dayId), saved);
  }
}
