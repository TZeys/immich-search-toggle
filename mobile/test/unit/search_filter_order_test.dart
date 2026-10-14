import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/models/search/search_filter.model.dart';

SearchFilter _filter({String? context, String? assetId, SmartSearchOrder? order}) => SearchFilter(
  context: context,
  assetId: assetId,
  order: order,
  people: {},
  location: SearchLocationFilter(),
  camera: SearchCameraFilter(),
  date: SearchDateFilter(),
  display: SearchDisplayFilters(isNotInAlbum: false, isArchive: false, isFavorite: false),
  rating: SearchRatingFilter(),
  mediaType: AssetType.other,
);

void main() {
  group('SearchFilter.smartQuery', () {
    test('passes the text through untouched when no order is set', () {
      expect(_filter(context: 'beach').smartQuery, 'beach');
      expect(_filter().smartQuery, isNull);
    });

    test('appends the newest-first token', () {
      expect(_filter(context: 'beach at sunset', order: SmartSearchOrder.newest).smartQuery, 'beach at sunset !date');
    });

    test('appends the best-match token', () {
      expect(_filter(context: '  dog  ', order: SmartSearchOrder.relevance).smartQuery, 'dog !best');
    });

    test('sends only the token for a similar-photos search', () {
      expect(_filter(assetId: 'a1', order: SmartSearchOrder.relevance).smartQuery, '!best');
      expect(_filter(context: '', assetId: 'a1', order: SmartSearchOrder.newest).smartQuery, '!date');
    });

    test('order takes part in equality so flipping it re-runs the search', () {
      final a = _filter(context: 'cat', order: SmartSearchOrder.newest);
      expect(a == a.copyWith(order: SmartSearchOrder.newest), isTrue);
      expect(a == a.copyWith(order: SmartSearchOrder.relevance), isFalse);
    });

    test('order alone does not make a search', () {
      expect(_filter(order: SmartSearchOrder.relevance).isEmpty, isTrue);
    });
  });
}
