import '../core/models.dart';
import '../core/query.dart';

class ResultPage {
  final List<Gallery> items;
  final String? next; // opaque cursor, null = end
  final int? total;
  ResultPage(this.items, {this.next, this.total});
}

typedef FavoriteFolder = ({String id, String name, int count});

class SourceException implements Exception {
  final String message;

  /// Why, when the source says: `login`, `notFound`, `limit` or its own.
  final String? code;
  SourceException(this.message, {this.code});
  @override
  String toString() => message;
}

abstract class Source {
  String get id;
  String get name;
  bool get signedIn;
  bool get hasFavorites;
  bool get canEditFavorites => false;

  /// The account sorts its favorites into folders.
  bool get hasFavoriteFolders => false;
  Future<List<FavoriteFolder>> favoriteFolders() async => const [];

  /// Lists besides normal search: key -> label.
  Map<String, String> get feeds => const {};

  /// Result orders: key -> label. The first is the default.
  Map<String, String> get sorts => const {};

  /// Whether [g] is in the account's favorites; null when unknown.
  bool? isFavorite(Gallery g) => null;

  /// Tags the account blacklists on the site, for importing as rules.
  bool get hasAccountBlacklist => false;
  Future<List<Tag>> accountBlacklist() async => const [];

  Future<ResultPage> search(SearchQuery q, {String? cursor});
  /// [folder] is a [favoriteFolders] id, or empty for all of them.
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = ''});
  Future<Gallery> detail(Gallery g);

  /// URL of page [index] (0-based). [attempt] > 0 asks for another server.
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false});
  /// [folder] is empty when the user didn't pick one.
  Future<bool> setFavorite(Gallery g, bool on, {String folder = ''}) =>
      throw SourceException('$name favorites are read-only in this app');
  Uri webUrl(Gallery g);

  /// Tags matching what the user is typing; count 0 = unknown.
  Future<List<({Tag tag, int count})>> suggest(String q) async => const [];

  /// Returns a gallery stub if [text] is a link or code for this source.
  Gallery? parseLink(String text);
}
